import test from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import { createHash, generateKeyPairSync } from "node:crypto";
import worker, { episodeIDs } from "./worker.js";

const xml = ids => "<rss><channel>" + ids.map(id =>
  '<item><guid isPermaLink="false">'+id+'</guid><enclosure url="https://example.org/file"/></item>'
).join("") + "</channel></rss>";

test("RSS identity survives reorder and rejects malformed and entity-bearing feeds", async () => {
  const ids = await episodeIDs(xml(["001","1"]));
  assert.notEqual(ids[0],ids[1]);
  assert.deepEqual(await episodeIDs(xml(["1","001"])), ids.reverse());
  await assert.rejects(episodeIDs("<rss>"));
  await assert.rejects(episodeIDs("<!DOCTYPE rss>"+xml(["one"])));
});

test("pair, baseline, coalesce new items, remove and prune", async t => {
  const sql = new DatabaseSync(":memory:");
  t.after(() => sql.close());
  sql.exec(readFileSync(new URL("./schema.sql",import.meta.url),"utf8"));
  const code = "b".repeat(64);
  sql.prepare("INSERT INTO devices(id) VALUES(?)").run(createHash("sha256").update(code).digest("hex"));
  const env = {
    DB: {
      prepare(query) {
        const statement = sql.prepare(query);
        let args = [];
        return {
          bind(...values) { args = values; return this; },
          run: () => ({meta:statement.run(...args)}),
          first: () => statement.get(...args),
          all: () => ({results:statement.all(...args)})
        };
      },
      batch: statements => statements.map(s => s.run())
    },
    KEY_ID:"fixture", TEAM_ID:"fixture", APNS_ENV:"sandbox",
    APNS_KEY:generateKeyPairSync("ec",{namedCurve:"prime256v1"}).privateKey.export({format:"pem",type:"pkcs8"})
  };
  const request = (method, shows, key=code, direct, refreshToken=true) => {
    const body = shows && JSON.stringify({shows,direct,token:refreshToken ? "a".repeat(64) : undefined});
    return worker.fetch(new Request("https://example.org/device",{method,body,
      headers:{authorization:"Bearer "+key,"content-length":String(body?.length ?? 0)}}),env);
  };
  assert.equal((await request("PUT",[123],"c".repeat(64))).status,401);
  assert.equal((await request("PUT",["https://example.org"])).status,400);
  assert.equal((await request("PUT",[],code,["https://example.org/rss?secret=1"])).status,400);
  assert.equal((await request("PUT",[123],code,[],false)).status,409);
  const registration = await request("PUT",[123],code,["https://example.org/rss"]);
  assert.deepEqual(await registration.json(),{states:["waiting","waiting"]});
  const lease = sql.prepare("SELECT token,expires FROM devices").get();
  const resumed = await request("PUT",[123,456],code,[],false);
  assert.deepEqual(await resumed.json(),{states:["waiting","waiting"]});
  assert.deepEqual(sql.prepare("SELECT token,expires FROM devices").get(),lease);
  assert.equal((await request("PUT",[123,123])).status,204);
  const ids = ["first"], pushes = [];
  t.mock.method(globalThis,"fetch",async (url,opts) => {
    if (String(url).startsWith("https://itunes.apple.com/"))
      return Response.json({results:[{collectionId:123,feedUrl:"https://example.org/rss"}]});
    if (String(url) === "https://example.org/rss") return new Response(xml(ids));
    pushes.push({url,opts});
    return new Response(null,{status:200});
  });
  const tick = async () => {
    sql.exec("UPDATE feeds SET due=0");
    await worker.scheduled({},env);
  };
  await tick();
  assert.equal(pushes.length,0);
  assert.deepEqual(await (await request("PUT",[123],code,[])).json(),{states:["active"]});
  ids.unshift("new","second");
  await tick();
  assert.equal(pushes.length,1);
  assert.match(pushes[0].url,/^https:\/\/api\.sandbox\.push\.apple\.com\//);
  assert.equal(pushes[0].opts.headers["apns-priority"],"5");
  assert.deepEqual(JSON.parse(pushes[0].opts.body),{aps:{"content-available":1},podium:"feeds"});
  await tick();
  assert.equal(sql.prepare("SELECT pending FROM devices").get().pending,0);
  assert.equal((await request("DELETE")).status,204);
  await tick();
  assert.equal(sql.prepare("SELECT token FROM devices").get().token,null);
  assert.equal(sql.prepare("SELECT count(*) AS n FROM feeds").get().n,0);
});

test("direct registration rejects credentials, private paths, queries and local addresses", async () => {
  const { publicFeed } = await import("./worker.js");
  assert.equal(publicFeed("https://podcasts.example.org/show/rss.xml"),true);
  assert.equal(publicFeed("https://feeds.acast.com/public/shows/00000000-1111-2222-3333-444444444444"),true);
  assert.equal(publicFeed("https://example.org/show?format=rss"),true);
  assert.equal(publicFeed("https://example.org/a-long-but-public-podcast-title-with-hyphens/rss"),true);
  for (const value of ["https://www.patreon.com/rss/example","https://feeds.acast.com/private/shows/123",
    "https://example.org/00000000-1111-2222-3333-444444444444","https://user:pass@example.org/feed","https://127.0.0.1/feed",
    "http://router.local/rss","https://example.org/private/feed","https://example.org/rss?key=value",
    "https://example.org/%70rivate","file:///tmp/feed"]) assert.equal(publicFeed(value),false);
});

test("Acast monitor stops at a complete item even across chunk boundaries", async () => {
  const { rssWindow } = await import("./worker.js");
  const keys = Array.from({length:32}, (_,i) => String(i));
  const prefix = xml(keys).split("</channel>")[0];
  const encode = text => new TextEncoder().encode(text);
  async function* archive() {
    yield encode(prefix.slice(0,-3));
    yield encode(prefix.slice(-3) + "<item>older");
    throw Error("Should not read the rest of the archive");
  }
  const recent = await rssWindow(archive(),true);
  assert.deepEqual(await episodeIDs(recent),await episodeIDs(xml(keys)));
  const full = xml([...keys,"older"]);
  assert.equal(await rssWindow([encode(full)],false),full);
  assert.equal(await rssWindow([encode(xml(["only"]))],true),xml(["only"]));
});

test("usage requires pairing and returns only account totals and the snapshot time", async t => {
  const code = "d".repeat(64);
  const digest = createHash("sha256").update(code).digest("hex");
  const env = {
    DB: { prepare: () => ({ bind: (_, id) => ({ first: () => id === digest ? {current:0} : null }) }) }
  };
  const usage = key => worker.fetch(new Request("https://example.org/usage", {
    headers: {Authorization:"Bearer " + key}
  }), env);
  let analytics = {errors:[{message:"unavailable"}]};
  const api = t.mock.method(globalThis, "fetch", async (url, options) => {
    assert.equal(url, "https://api.cloudflare.com/client/v4/graphql");
    assert.equal(options.headers.Authorization, "Bearer fixture");
    assert.equal(options.redirect, "manual");
    assert.equal(JSON.parse(options.body).variables.account, "account");
    return Response.json(analytics);
  });
  assert.equal((await usage("e".repeat(64))).status, 401);
  assert.equal((await usage(code)).status, 503);
  assert.equal(api.mock.callCount(), 0);
  env.ANALYTICS_ACCOUNT_ID = "account";
  env.ANALYTICS_TOKEN = "fixture";
  assert.equal((await usage(code)).status, 502);
  const account = {workersInvocationsAdaptive:[{sum:{requests:123}}], d1AnalyticsAdaptiveGroups:[]};
  analytics = {data:{viewer:{accounts:[account]}}};
  assert.equal((await usage(code)).status, 502);
  account.d1AnalyticsAdaptiveGroups.push({sum:{rowsRead:321, rowsWritten:0}});
  const result = await usage(code);
  assert.equal(result.headers.get("Cache-Control"), "no-store");
  const {asOf, ...counts} = await result.json();
  assert.ok(Number.isFinite(Date.parse(asOf)));
  assert.deepEqual(counts, {requests:123, rowsRead:321, rowsWritten:0});
});
