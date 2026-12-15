import UIKit
import UserNotifications
import UserNotificationsUI

final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private let cover = UIImageView()
    private let show = UILabel()
    private let episode = UILabel()
    private let duration = UILabel()
    private let divider = UIView()
    private let notes = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.layer.cornerRadius = 4
        divider.backgroundColor = .separator
        show.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        episode.font = .preferredFont(forTextStyle: .subheadline)
        episode.numberOfLines = 2
        duration.font = .preferredFont(forTextStyle: .caption1)
        duration.textColor = .secondaryLabel
        notes.font = .preferredFont(forTextStyle: .subheadline)
        notes.numberOfLines = 10
        for label in [show, episode, duration, notes] {
            label.adjustsFontForContentSizeCategory = true
            label.lineBreakMode = .byTruncatingTail
        }
        for item in [cover, show, episode, duration, divider, notes] {
            view.addSubview(item)
        }
    }

    func didReceive(_ notification: UNNotification) {
        loadViewIfNeeded()
        let content = notification.request.content
        show.text = content.title
        // Previously delivered alerts put the episode in the subtitle and notes in the body.
        episode.text = content.subtitle.isEmpty ? content.body : content.subtitle
        duration.text = content.userInfo["episodeDuration"] as? String
        notes.text = content.userInfo["episodeNotes"] as? String ?? (content.subtitle.isEmpty ? "" : content.body)
        cover.image = content.attachments.first.flatMap { attachment -> UIImage? in
            let url = attachment.url
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        }
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Measure against the host's actual width. The initial size ratio is only a placeholder.
        let width = view.bounds.width
        let inset: CGFloat = 14
        guard show.text != nil, width > 110 else { return }
        let available = width - 2 * inset
        let coverSize: CGFloat = cover.image == nil ? 0 : 60
        let offset = coverSize == 0 ? 0 : coverSize + 12
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        cover.frame = CGRect(x: rtl ? inset : width - inset - coverSize, y: inset, width: coverSize, height: coverSize)
        let textWidth = available - offset
        var y = inset
        for label in [show, episode, duration] {
            label.isHidden = label.text?.isEmpty != false
            guard !label.isHidden else { continue }
            if y > inset { y += 3 }
            let height = ceil(label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
            label.frame = CGRect(x: rtl ? inset + offset : inset, y: y, width: textWidth, height: height)
            y += height
        }
        y = max(y, inset + coverSize)
        notes.isHidden = notes.text?.isEmpty != false
        divider.isHidden = notes.isHidden
        if !notes.isHidden {
            y += inset
            divider.frame = CGRect(x: inset, y: y, width: available, height: 1 / traitCollection.displayScale)
            y += inset
            let height = ceil(notes.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude)).height)
            notes.frame = CGRect(x: inset, y: y, width: available, height: height)
            y += height
        }
        let size = CGSize(width: width, height: y + inset)
        if preferredContentSize != size { preferredContentSize = size }
    }
}
