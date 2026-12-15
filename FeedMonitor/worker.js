import { XMLParser, XMLValidator } from "fast-xml-parser";

const bytes = s => new TextEncoder().encode(s);
const hex = async s => Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes(s))),
  n => n.toString(16).padStart(2, "0")).join("");
const now = () => Math.floor(Date.now() / 1000);
const response = status => new Response(null, { status });

// Never accept arbitrary network targets from a registration.
function publicHost(host) {
  return /^(?:[a-z0-9-]+\.)+[a-z]{2,63}$/i.test(host) &&
    !/(?:^|\.)(?:local|internal|localhost|home|lan|test|invalid|example|arpa|onion|workers\.dev)$/i.test(host);
}

export function publicFeed(input) {
  if (typeof input !== "string" || input.length > 2048 ||
      !/^https?:\/\/[a-z0-9.-]+(?:\/[a-z0-9._~\/-]*)?(?:\?(?:format=rss|format=xml|output=rss|feed=rss2?|feed=podcast))?$/i.test(input)) return false;
  try {
    const url = new URL(input);
    const path = url.pathname.toLowerCase();
    const location = url.hostname + path;
    if (!publicHost(url.hostname) || location.includes("patreon") ||
        /(?:^|[./_-])(?:private|premium|members?|subscribers?|secret|password|token|auth|paid|exclusive|access|secure|personal)(?:[./_-]|$)/.test(location)) return false;
    if (url.hostname === "feeds.acast.com") return path.startsWith("/public/shows/");
    // Only this verified public Captivate UUID (Nick Abbot – The Whole Show).
    const wholeShow = "https://feeds.captivate.fm/b293ecf7-a4de-4662-9e5b-3a609afd75b4";
    if (input === wholeShow || input === wholeShow + "/") return true;
    if (["www.omnycontent.com","omnycontent.com"].includes(url.hostname))
      return path.startsWith("/d/playlist/") && path.endsWith("/podcast.rss");
    return !/[a-z0-9_]{32,}|[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}/.test(location);
  } catch { return false; }
}

// Only personal Patreon RSS endpoints may use encrypted registration.
export function patreonFeed(input) {
  return typeof input === "string" && input.length <= 2048 &&
    /^https:\/\/(?:www\.)?patreon\.com\/rss(?:\/[A-Za-z0-9_-]+)?\/?\?(?:show=[0-9]+&)?auth=[A-Za-z0-9._~%+=-]+(?:&show=[0-9]+)?$/.test(input) &&
    new URL(input).searchParams.size <= 2;
}

const privatePrefix = "patreon:v1:";
const hasKey = env => typeof env.PRIVATE_FEED_KEY === "string" && /^[a-f0-9]{64}$/.test(env.PRIVATE_FEED_KEY);

async function privateKey(env) {
  if (!hasKey(env)) throw new FeedError("key");
  const raw = Uint8Array.from(env.PRIVATE_FEED_KEY.match(/../g), pair => parseInt(pair,16));
  return crypto.subtle.importKey("raw",raw,"AES-GCM",false,["encrypt","decrypt"]);
}

async function privateRow(key, device, url) {
  // Disjoint from public URL IDs. Separate subscriptions even for identical links on two phones.
  const id = -(2**52) - 1 - parseInt((await hex(device + ":" + url)).slice(0,12),16);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encrypted = await crypto.subtle.encrypt({name:"AES-GCM",iv,additionalData:bytes(String(id))},key,bytes(url));
  return {id,url:privatePrefix + btoa(String.fromCharCode(...iv,...new Uint8Array(encrypted)))};
}

async function privateURL(env, feed) {
  try {
    const data = Uint8Array.from(atob(feed.url.slice(privatePrefix.length)), c => c.charCodeAt(0));
    const plain = await crypto.subtle.decrypt({name:"AES-GCM",iv:data.slice(0,12),additionalData:bytes(String(feed.show))},
      await privateKey(env),data.slice(12));
    const url = new TextDecoder().decode(plain);
    if (patreonFeed(url)) return url;
  } catch { /* Never log credentials or decryption errors. */ }
  throw new FeedError("key");
}

async function usage(env) {
  if (!env.ANALYTICS_TOKEN || !env.ANALYTICS_ACCOUNT_ID) return response(503);
  const end = new Date().toISOString().split(".")[0] + "Z";
  const day = end.slice(0,10);
  // No dimensions or resource filters: quotas are shared across the account.
  const query = `query Usage($account: string!) {
    viewer {
      accounts(filter: {accountTag: $account}) {
        workersInvocationsAdaptive(limit: 1, filter: {
          datetime_geq: "${day}T00:00:00Z", datetime_leq: "${end}"
        }) { sum { requests } }
        d1AnalyticsAdaptiveGroups(limit: 1, filter: {
          date_geq: "${day}", date_leq: "${day}"
        }) { sum { rowsRead rowsWritten } }
      }
    }
  }`;
  try {
    const result = await fetch("https://api.cloudflare.com/client/v4/graphql", {
      method: "POST", redirect: "manual", signal: AbortSignal.timeout(8000),
      headers: {Authorization: "Bearer " + env.ANALYTICS_TOKEN, "Content-Type": "application/json"},
      body: JSON.stringify({query, variables: {account: env.ANALYTICS_ACCOUNT_ID}})
    });
    if (!result.ok) return response(502);
    const {data, errors} = await result.json();
    const account = data?.viewer?.accounts?.[0];
    const {requests} = account?.workersInvocationsAdaptive?.[0]?.sum ?? {};
    const {rowsRead, rowsWritten} = account?.d1AnalyticsAdaptiveGroups?.[0]?.sum ?? {};
    if (errors?.length || ![requests, rowsRead, rowsWritten].every(n => Number.isSafeInteger(n) && n >= 0))
      return response(502);
    return Response.json({requests, rowsRead, rowsWritten, asOf: end}, {headers: {"Cache-Control":"no-store"}});
  } catch {
    return response(502);
  }
}

// Shared feeds are fetched once at the shortest subscriber interval.
// Devices registered before interval support retain hourly checks.
const intervalSeconds = `(SELECT 60 * coalesce(min(coalesce(p.minutes,60)),60)
  FROM subscriptions s LEFT JOIN polling p ON p.device=s.device WHERE s.show=feeds.show)`;

async function register(request, env) {
  const db = env.DB;
  const path = new URL(request.url).pathname;
  const wantsUsage = path === "/usage" && request.method === "GET";
  const wantsChanges = path === "/changes" && request.method === "GET";
  if (!wantsUsage && !wantsChanges && (path !== "/device" || !["GET", "PUT", "DELETE"].includes(request.method)))
    return response(404);
  const code = request.headers.get("authorization")?.match(/^Bearer ([a-f0-9]{64})$/)?.[1];
  if (!code) return response(401);
  const id = await hex(code);
  const device = await db.prepare("SELECT token IS NOT NULL AND expires > ? AS current FROM devices WHERE id=?")
    .bind(now(), id).first();
  if (!device) return response(401);
  if (wantsUsage) return usage(env);
  if (wantsChanges) {
    if (!device.current) return response(409);
    // APNs can collapse wakeups. Return the latest change per subscribed feed
    // without exposing URLs or requiring an acknowledgement before import.
    const changes = await db.prepare(`SELECT c.show, c.changed FROM subscriptions s
      JOIN feed_changes c ON c.show=s.show WHERE s.device=? AND c.changed>=?`)
      .bind(id,now()-86400).all();
    return Response.json(changes.results,{headers:{"Cache-Control":"no-store"}});
  }
  if (request.method === "GET")
    return new Response(null,{headers:{"Cache-Control":"no-store","Podium-Patreon":hasKey(env) ? "1" : "0"}});
  if (request.method === "DELETE") {
    await clear(db, id);
    return response(204);
  }
  if (!(Number(request.headers.get("content-length")) > 0 && Number(request.headers.get("content-length")) <= 262144))
    return response(413);
  const { token, shows, direct, patreon = [], pollMinutes = 60 } = await request.json().catch(() => null) ?? {};
  if (![15,30,60,120].includes(pollMinutes)) return response(400);
  // A paired client can sync while waiting for APNs, without extending its token lease.
  if (token === undefined && !device.current) return response(409);
  if ((token !== undefined && (typeof token !== "string" || !/^(?:[a-f0-9]{2}){16,256}$/.test(token))) ||
      !Array.isArray(shows) || shows.length > 500 || !shows.every(n => Number.isSafeInteger(n) && n > 0))
    return response(400);
  const urls = direct === undefined ? [] : direct;
  if (!Array.isArray(urls) || !Array.isArray(patreon) || shows.length + urls.length + patreon.length > 500 ||
      !urls.every(publicFeed) || !patreon.every(patreonFeed))
    return response(400);
  // Reserve negative, exactly representable integers for URL-based feeds.
  const rows = await Promise.all(urls.map(async url => ({
    id: -1 - parseInt((await hex(url)).slice(0,13),16), url
  })));
  if (patreon.length) {
    if (!hasKey(env)) return response(503);
    const key = await privateKey(env);
    rows.push(...await Promise.all(patreon.map(url => privateRow(key,id,url))));
  }
  const keys = [...shows,...rows.map(r => r.id)];
  const list = JSON.stringify(keys);
  await db.batch([
    ...(token === undefined ? [] : [
      db.prepare("UPDATE devices SET token=?, expires=? WHERE id=?").bind(token, now()+30*86400, id)
    ]),
    db.prepare(`INSERT INTO polling(device,minutes) VALUES(?,?)
      ON CONFLICT(device) DO UPDATE SET minutes=excluded.minutes WHERE minutes<>excluded.minutes`)
      .bind(id,pollMinutes),
    db.prepare("DELETE FROM subscriptions WHERE device=?").bind(id),
    db.prepare("INSERT OR IGNORE INTO subscriptions SELECT devices.id,j.value FROM devices,json_each(?) j WHERE devices.id=? AND token IS NOT NULL AND expires>?").bind(list,id,now()),
    db.prepare("INSERT OR IGNORE INTO feeds(show) SELECT value FROM json_each(?)").bind(JSON.stringify(shows)),
    // Re-encrypt personal links after key rotation without resetting their baseline or schedule.
    db.prepare(`INSERT INTO feeds(show,url)
      SELECT json_extract(value,'$.id'),json_extract(value,'$.url') FROM json_each(?) WHERE true
      ON CONFLICT(show) DO UPDATE SET url=excluded.url WHERE excluded.url LIKE 'patreon:v1:%'`)
      .bind(JSON.stringify(rows)),
    // Anchor changes to the last check so repeated syncs never postpone a poll.
    db.prepare(`UPDATE feeds SET due=c.attempted + ${intervalSeconds}
      FROM feed_checks c WHERE feeds.show=c.show AND c.state='active'
      AND feeds.show IN (SELECT value FROM json_each(?))
      AND feeds.due<>c.attempted + ${intervalSeconds}`).bind(list)
  ]);
  if (direct === undefined) return response(204); // Original iPhone client
  const states = await db.prepare(`SELECT j.key,
    CASE WHEN f.due=0 THEN 'waiting'
      WHEN c.state='checking' AND c.attempted < unixepoch()-120 THEN 'failed'
      WHEN c.state IS NOT NULL THEN c.state WHEN f.seen IS NOT NULL THEN 'active'
      ELSE 'failed' END AS state
    FROM json_each(?) j JOIN feeds f ON f.show=j.value
    LEFT JOIN feed_checks c ON c.show=f.show ORDER BY j.key`).bind(list).all();
  return Response.json({states:states.results.map(r => r.state), pollMinutes}, {headers:{"Cache-Control":"no-store"}});
}

async function clear(db, id, token = null) {
  await db.batch([
    db.prepare("UPDATE devices SET token=NULL,expires=0,pending=0,retry=0 WHERE id=? AND (? IS NULL OR token=?)")
      .bind(id,token,token),
    db.prepare("DELETE FROM subscriptions WHERE device=? AND EXISTS(SELECT 1 FROM devices WHERE id=? AND token IS NULL)")
      .bind(id,id)
  ]);
}

// Use the enclosure only when the publisher omits a GUID. Ignore metadata edits and reordering.
export async function episodeIDs(xml) {
  if (/<!DOCTYPE/i.test(xml) || XMLValidator.validate(xml) !== true) throw Error("Invalid RSS");
  const parsed = new XMLParser({ ignoreAttributes:false, parseTagValue:false, processEntities:false,
    isArray: (_, path) => path === "rss.channel.item" }).parse(xml);
  const items = parsed?.rss?.channel?.item;
  if (!Array.isArray(items)) throw Error("Missing RSS items");
  const keys = items.flatMap(item => {
    const enclosure = [item?.enclosure].flat()[0]?.["@_url"];
    const guid = item?.guid?.["#text"] ?? item?.guid;
    return enclosure ? [typeof guid === "string" && guid || enclosure] : [];
  });
  if (!keys.length || keys.length > 20000) throw Error("Unsupported feed");
  const result = [];
  for (let i=0; i<keys.length; i+=100)
    result.push(...await Promise.all(keys.slice(i,i+100).map(async key => (await hex(key)).slice(0,20))));
  return result;
}

// Acast and Patreon publish newest first. Bound work to the recent window even for multi-year archives.
// Keep the full XML parser for validation, GUIDs and enclosures.
export async function rssWindow(body, newestFirst) {
  const decoder = new TextDecoder("utf-8", {fatal:true});
  let xml = "", size = 0, cursor = 0, count = 0;
  const end = "</item>";
  for await (const chunk of body) {
    size += chunk.length;
    if (size > 8_000_000) throw new FeedError("oversize");
    xml += decoder.decode(chunk, {stream:true});
    if (!newestFirst) continue;
    let index;
    while ((index = xml.indexOf(end,cursor)) !== -1) {
      cursor = index + end.length;
      if (++count === 32) return xml.slice(0,cursor) + "</channel></rss>";
    }
    // Retain partial closing tags across stream boundaries.
    cursor = Math.max(cursor,xml.length-end.length+1);
  }
  return xml + decoder.decode();
}

async function readRSS(url, headers, personal) {
  const origin = new URL(url);
  const newestFirst = personal || origin.hostname === "feeds.acast.com" && origin.pathname.startsWith("/public/shows/");
  const signal = AbortSignal.timeout(15000);
  let secure = false;
  for (let i=0; i<=4; i++) {
    const target = new URL(url);
    if (!["https:", "http:"].includes(target.protocol) || (secure && target.protocol !== "https:") ||
        !publicHost(target.hostname) || target.username || target.password || target.port ||
        (personal ? !patreonFeed(url) : target.hostname.includes("patreon")))
      throw Error("Unsupported URL");
    secure = target.protocol === "https:";
    const res = await fetch(target, { headers, redirect:"manual", signal, ...(personal ? {cache:"no-store"} : {}) });
    if (res.status === 304 && Object.keys(headers).length) return null;
    if ([301,302,303,307,308].includes(res.status) && res.headers.has("location")) {
      await res.body?.cancel();
      url = new URL(res.headers.get("location"), target);
      continue;
    }
    if (!res.ok) throw Error("Feed unavailable");
    const xml = await rssWindow(res.body,newestFirst);
    try {
      return { ids:await episodeIDs(xml), headers:res.headers };
    } catch { throw new FeedError("parse"); }
  }
  throw Error("Redirect limit");
}

function checkState(db, show, state, time) {
  return db.prepare("INSERT OR REPLACE INTO feed_checks(show,state,attempted) SELECT show,?,? FROM feeds WHERE show=?")
    .bind(state,time,show);
}

async function poll(env, feed, time) {
  const db = env.DB;
  const claim = await db.prepare(`UPDATE feeds SET due=? + ${intervalSeconds} WHERE show=? AND due<=?`)
    .bind(time,feed.show,time).run();
  if (!claim.meta.changes) return;
  await checkState(db,feed.show,"checking",time).run();
  try {
    await refresh(env,feed,time);
    await checkState(db,feed.show,"active",time).run();
  } catch (error) {
    const state = error instanceof FeedError ? error.message : "failed";
    await db.batch([
      checkState(db,feed.show,state,time),
      db.prepare("UPDATE feeds SET due=? WHERE show=? AND due<?").bind(time+3600,feed.show,time+3600)
    ]);
    console.warn("Feed check failed",state);
  }
}

class FeedError extends Error {}

async function refresh(env,feed,time) {
  const db = env.DB;
  const personal = feed.url?.startsWith(privatePrefix);
  let url = personal ? await privateURL(env,feed) : feed.url;
  if (feed.show > 0 && (!url || feed.resolved < time-7*86400)) {
    try {
      const result = await fetch("https://itunes.apple.com/lookup?country=gb&id="+feed.show,
        {signal:AbortSignal.timeout(8000),redirect:"manual"});
      if (!result.ok) throw new FeedError("lookup");
      url = (await result.json()).results.find(r => r.collectionId === feed.show)?.feedUrl;
      if (!url) throw new FeedError("unlisted");
    } catch (error) {
      if (!feed.url) throw error instanceof FeedError ? error : new FeedError("lookup");
      url = feed.url;
    }
  }
  const headers = {};
  if (url === feed.url && feed.etag) headers["If-None-Match"] = feed.etag;
  if (url === feed.url && feed.modified) headers["If-Modified-Since"] = feed.modified;
  const rss = await readRSS(url,headers,personal).catch(error => {
    throw error instanceof FeedError ? error : new FeedError("download");
  });
  if (!rss) {
    if (feed.resolved < time-7*86400)
      await db.prepare("UPDATE feeds SET resolved=? WHERE show=?").bind(time,feed.show).run();
    return;
  }
  const old = new Set(JSON.parse(feed.seen ?? "[]"));
  const writes = [db.prepare("UPDATE feeds SET url=coalesce(?,url),resolved=?,seen=?,etag=?,modified=? WHERE show=?")
    .bind(personal ? null : url, !feed.url || feed.resolved < time-7*86400 ? time : feed.resolved,
      JSON.stringify(rss.ids),personal ? null : rss.headers.get("etag"),
      personal ? null : rss.headers.get("last-modified"),feed.show)];
  if (old.size && rss.ids.some(id => !old.has(id))) {
    writes.push(db.prepare(`INSERT INTO feed_changes(show,changed) VALUES(?,?)
      ON CONFLICT(show) DO UPDATE SET changed=max(changed,excluded.changed)`).bind(feed.show,time));
    writes.push(db.prepare("UPDATE devices SET pending=? WHERE id IN (SELECT device FROM subscriptions WHERE show=?)")
      .bind(time,feed.show));
  }
  await db.batch(writes);
}

const base64 = data => btoa(String.fromCharCode(...data)).replaceAll("+","-").replaceAll("/","_").replace(/=+$/,"");
let cached;
async function jwt(env) {
  if (cached && cached.until > now()) return cached.value;
  const pem = env.APNS_KEY.replace(/-----[^-]+-----|\s/g,"");
  const key = await crypto.subtle.importKey("pkcs8", Uint8Array.from(atob(pem), c=>c.charCodeAt(0)),
    {name:"ECDSA",namedCurve:"P-256"},false,["sign"]);
  const encode = obj => base64(bytes(JSON.stringify(obj)));
  const input = encode({alg:"ES256",kid:env.KEY_ID})+"."+encode({iss:env.TEAM_ID,iat:now()});
  const signature = await crypto.subtle.sign({name:"ECDSA",hash:"SHA-256"},key,bytes(input));
  cached = {value:input+"."+base64(new Uint8Array(signature)),until:now()+2700};
  return cached.value;
}

async function push(env, device) {
  // Claim delivery before contacting Apple. Overlapping cron runs and a newer
  // pending change must both respect the same per-device cooldown.
  const time = now();
  const claim = await env.DB.prepare(`UPDATE devices SET retry=?
    WHERE id=? AND token=? AND pending=? AND retry<=?`)
    .bind(time+900,device.id,device.token,device.pending,time).run();
  if (!claim.meta.changes) return;
  const host = env.APNS_ENV === "production" ? "api.push.apple.com" : "api.sandbox.push.apple.com";
  const res = await fetch("https://"+host+"/3/device/"+device.token, {
    method:"POST", redirect:"manual",signal:AbortSignal.timeout(10000),
    headers:{authorization:"bearer "+await jwt(env),"apns-topic":"org.philipcook.Podcasts",
      "apns-push-type":"background","apns-priority":"5","apns-collapse-id":"feeds",
      "apns-expiration":String(time+3600)},
    body:JSON.stringify({aps:{"content-available":1},podium:"feeds"})
  });
  if (res.status === 410) return clear(env.DB,device.id,device.token);
  if (!res.ok) return console.warn("Push failed",res.status);
  await env.DB.prepare(`UPDATE devices SET pending=CASE WHEN pending=? THEN 0 ELSE pending END,
    retry=? WHERE id=? AND token=?`)
    .bind(device.pending,time+1800,device.id,device.token).run();
}

export default {
  fetch: (request,env) => register(request,env),
  async scheduled(_,env) {
    const db = env.DB, time = now();
    await db.batch([
      db.prepare("UPDATE devices SET token=NULL,pending=0 WHERE token IS NOT NULL AND expires<=?").bind(time),
      db.prepare("DELETE FROM subscriptions WHERE device IN (SELECT id FROM devices WHERE token IS NULL)"),
      db.prepare("DELETE FROM feeds WHERE NOT EXISTS (SELECT 1 FROM subscriptions WHERE subscriptions.show=feeds.show)")
    ]);
    const feeds = await db.prepare("SELECT * FROM feeds WHERE due<=? ORDER BY due LIMIT 6").bind(time).all();
    for (const feed of feeds.results) {
      try { await poll(env,feed,time); } catch { console.warn("Feed check failed"); }
    }
    const devices = await db.prepare("SELECT * FROM devices WHERE pending>0 AND retry<=? ORDER BY pending LIMIT 8")
      .bind(time).all();
    for (const device of devices.results) {
      try { await push(env,device); } catch { console.warn("Push unavailable"); }
    }
  }
};
