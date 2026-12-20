// SPDX-License-Identifier: MIT

#if DEBUG
import Foundation

extension PreviewData {
    static let quoteChainMessages: [MailMessage] = [
        MailMessage(
            id: "html-quote-chain-1",
            threadID: "html-quote-chain",
            senderName: "Rowan Ellis",
            senderEmail: "rowan@html-lab.test",
            subject: "HTML Lab · Deep quoted conversation",
            timestamp: Int64(referenceDate.addingTimeInterval(-48 * 60).timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize(quoteChainOpeningHTML),
            bodyText: "Can we keep the comparison table and the annotated timeline?",
            rfcMessageID: "<html-quote-chain-1@html-lab.test>",
            recipients: [
                MessageRecipient(name: "Demo User", email: PreviewMailState.accountEmail, kind: "to"),
                MessageRecipient(name: "Mina Park", email: "mina@html-lab.test", kind: "cc"),
            ]
        ),
        MailMessage(
            id: "html-quote-chain-2",
            threadID: "html-quote-chain",
            senderName: "Demo User",
            senderEmail: PreviewMailState.accountEmail,
            subject: "Re: HTML Lab · Deep quoted conversation",
            timestamp: Int64(referenceDate.addingTimeInterval(-29 * 60).timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize(quoteChainMiddleHTML),
            bodyText: "Yes. I tightened the table and added a mobile treatment.",
            rfcMessageID: "<html-quote-chain-2@html-lab.test>",
            inReplyTo: "<html-quote-chain-1@html-lab.test>",
            references: ["<html-quote-chain-1@html-lab.test>"],
            recipients: [
                MessageRecipient(name: "Rowan Ellis", email: "rowan@html-lab.test", kind: "to"),
                MessageRecipient(name: "Mina Park", email: "mina@html-lab.test", kind: "cc"),
            ]
        ),
        MailMessage(
            id: "html-quote-chain-3",
            threadID: "html-quote-chain",
            senderName: "Mina Park",
            senderEmail: "mina@html-lab.test",
            subject: "Re: HTML Lab · Deep quoted conversation",
            timestamp: Int64(referenceDate.addingTimeInterval(-18 * 60).timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize("""
            <p>The annotations look good. I added the launch-owner notes and kept the comparison table intact.</p>
            <div class="gmail_quote">
              <blockquote type="cite"><p>Yes. I tightened the table and added a mobile treatment.</p></blockquote>
            </div>
            """),
            bodyText: "The annotations look good. I added the launch-owner notes and kept the comparison table intact.",
            rfcMessageID: "<html-quote-chain-3@html-lab.test>",
            inReplyTo: "<html-quote-chain-2@html-lab.test>",
            references: [
                "<html-quote-chain-1@html-lab.test>",
                "<html-quote-chain-2@html-lab.test>",
            ],
            recipients: [
                MessageRecipient(name: "Demo User", email: PreviewMailState.accountEmail, kind: "to"),
                MessageRecipient(name: "Rowan Ellis", email: "rowan@html-lab.test", kind: "cc"),
            ]
        ),
        MailMessage(
            id: "html-quote-chain-4",
            threadID: "html-quote-chain",
            senderName: "Rowan Ellis",
            senderEmail: "rowan@html-lab.test",
            subject: "Re: HTML Lab · Deep quoted conversation",
            timestamp: Int64(referenceDate.addingTimeInterval(-10 * 60).timeIntervalSince1970),
            bodyHTML: MailHTMLSanitizer.sanitize(quoteChainLatestHTML),
            bodyText: "Perfect. The inline reply should sit directly beneath this whole conversation.",
            rfcMessageID: "<html-quote-chain-4@html-lab.test>",
            inReplyTo: "<html-quote-chain-3@html-lab.test>",
            references: [
                "<html-quote-chain-1@html-lab.test>",
                "<html-quote-chain-2@html-lab.test>",
                "<html-quote-chain-3@html-lab.test>",
            ],
            recipients: [
                MessageRecipient(name: "Demo User", email: PreviewMailState.accountEmail, kind: "to"),
                MessageRecipient(name: "Mina Park", email: "mina@html-lab.test", kind: "cc"),
            ]
        ),
    ]

    static let responsiveNewsletterHTML = #"""
    <style>
      :root { color-scheme: light dark; supported-color-schemes: light dark; }
      .nl-wrap { background:#eef1f5; padding:28px 12px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:#17191d; }
      .nl-card { width:100%; max-width:680px; margin:0 auto; background:#ffffff; border:1px solid #dfe3e8; border-radius:20px; overflow:hidden; }
      .nl-hero { padding:42px 44px 34px; background:linear-gradient(135deg,#101216 0%,#2c3139 58%,#4f5968 100%); color:#ffffff; }
      .nl-kicker { margin:0 0 14px; font-size:12px; font-weight:750; letter-spacing:.14em; text-transform:uppercase; opacity:.72; }
      .nl-title { margin:0; max-width:540px; font-size:38px; line-height:1.06; letter-spacing:-.035em; }
      .nl-copy { margin:18px 0 0; max-width:520px; color:#d9dee6; font-size:16px; line-height:1.55; }
      .nl-body { padding:34px 44px 42px; }
      .metric { width:33.333%; padding:16px; background:#f7f8fa; border:1px solid #e7e9ed; vertical-align:top; }
      .metric strong { display:block; font-size:25px; letter-spacing:-.03em; }
      .metric span { display:block; margin-top:5px; color:#616975; font-size:12px; line-height:1.35; }
      .story { padding:24px 0; border-bottom:1px solid #eceef1; }
      .story:last-child { border-bottom:0; }
      .story h2 { margin:0 0 8px; font-size:20px; line-height:1.22; }
      .story p { margin:0; color:#4f5661; line-height:1.65; }
      .cta { display:inline-block; margin-top:18px; padding:11px 16px; border-radius:999px; background:#17191d; color:#fff !important; text-decoration:none; font-weight:700; }
      @media (max-width:620px) {
        .nl-wrap { padding:0; } .nl-card { border-radius:0; border-left:0; border-right:0; }
        .nl-hero,.nl-body { padding:28px 22px; } .nl-title { font-size:30px; }
        .metric { display:block; width:auto; margin-bottom:8px; }
      }
      @media (prefers-color-scheme:dark) {
        .nl-wrap { background:#101113; color:#f4f5f7; } .nl-card { background:#1b1d20; border-color:#34383e; }
        .nl-body { background:#1b1d20; } .metric { background:#24272b; border-color:#393d43; }
        .metric span,.story p { color:#b8bec7; } .story { border-color:#34383e; }
        .cta { background:#f4f5f7; color:#17191d !important; }
      }
    </style>
    <div class="nl-wrap">
      <table role="presentation" class="nl-card" cellpadding="0" cellspacing="0">
        <tr><td class="nl-hero">
          <p class="nl-kicker">HTML Lab / Field Notes 042</p>
          <h1 class="nl-title">Designing email that survives every strange client</h1>
          <p class="nl-copy">A responsive editorial fixture mixing old-school tables with modern CSS, intentional fallbacks, and a real dark-mode palette.</p>
        </td></tr>
        <tr><td class="nl-body">
          <table role="presentation" width="100%" cellpadding="0" cellspacing="8">
            <tr>
              <td class="metric"><strong>680px</strong><span>maximum reading width with a fluid outer shell</span></td>
              <td class="metric"><strong>3 modes</strong><span>wide, compact, and system-dark presentations</span></td>
              <td class="metric"><strong>0 calls</strong><span>all visuals are CSS; the fixture is fully local</span></td>
            </tr>
          </table>
          <div class="story"><h2>Hybrid by design</h2><p>Presentation tables hold the geometry while headings, lists, and links stress the author-style policy.</p></div>
          <div class="story"><h2>Fluid under pressure</h2><p>The same card must remain legible when the conversation pane narrows, the system font grows, or a long subject wraps.</p><a class="cta" href="https://example.test/field-notes">Read field notes →</a></div>
        </td></tr>
      </table>
    </div>
    <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    static let transactionalReceiptHTML = #"""
    <style>
      .receipt { max-width:720px; margin:auto; padding:30px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:#202228; }
      .receipt table { border-collapse:collapse; }
      .receipt .panel { border:1px solid #dfe2e7; border-radius:16px; overflow:hidden; }
      .receipt .head { padding:24px 26px; background:#f4f6f8; }
      .receipt .mono { font-family:ui-monospace,SFMono-Regular,Menlo,monospace; overflow-wrap:anywhere; }
      .receipt .line td { padding:15px 18px; border-top:1px solid #e7e9ed; vertical-align:top; }
      .receipt .qty { width:52px; text-align:center; color:#69707a; }
      .receipt .price { width:110px; text-align:right; white-space:nowrap; }
      .receipt .total td { padding:10px 18px; }
      .receipt .grand td { padding-top:16px; border-top:2px solid #202228; font-size:18px; font-weight:800; }
      .timeline { table-layout:fixed; margin-top:28px; }
      .timeline td { position:relative; padding:26px 10px 0; text-align:center; color:#666e78; font-size:12px; }
      .timeline td:before { content:""; position:absolute; left:0; right:0; top:8px; height:3px; background:#d9dde3; }
      .timeline td.done:before { background:#1d8f5a; }
      .timeline b { display:block; color:#202228; margin-bottom:4px; }
      @media (max-width:560px) { .receipt { padding:12px; } .receipt .head,.receipt .line td { padding-left:12px; padding-right:12px; } .receipt .sku { display:none; } }
      @media (prefers-color-scheme:dark) {
        .receipt { color:#f2f3f5; } .receipt .panel { border-color:#3b3f46; } .receipt .head { background:#25282d; }
        .receipt .line td { border-color:#363a40; } .receipt .grand td { border-color:#f2f3f5; }
        .timeline b { color:#f2f3f5; } .timeline td { color:#abb1ba; }
      }
    </style>
    <div class="receipt">
      <table role="presentation" width="100%" class="panel">
        <tr><td class="head" colspan="3">
          <table role="presentation" width="100%"><tr>
            <td><strong style="font-size:24px">Northstar Supply</strong><br><span style="color:#69707a">Receipt and fulfillment update</span></td>
            <td align="right"><span class="mono">#ZM-2026-009481</span><br><small>26 July 2026</small></td>
          </tr></table>
        </td></tr>
        <tr class="line"><td><strong>Studio light bar</strong><br><small class="sku mono">SKU LIGHT-BAR-1200 / brushed graphite</small></td><td class="qty">2</td><td class="price">$438.00</td></tr>
        <tr class="line"><td><strong>Mounting kit</strong><br><small class="sku mono">SKU MOUNT-KIT-ULTRA-LONG-IDENTIFIER-7F4A92C18B</small></td><td class="qty">1</td><td class="price">$74.00</td></tr>
        <tr class="line"><td><strong>Priority handling</strong><br><small>Carbon-neutral dispatch window</small></td><td class="qty">—</td><td class="price">$18.00</td></tr>
        <tr class="total"><td colspan="2" align="right">Subtotal</td><td class="price">$530.00</td></tr>
        <tr class="total"><td colspan="2" align="right">VAT <sup>20%</sup></td><td class="price">$106.00</td></tr>
        <tr class="total grand"><td colspan="2" align="right">Total paid</td><td class="price">$636.00</td></tr>
      </table>
      <table role="presentation" width="100%" class="timeline"><tr>
        <td class="done"><b>Paid</b>09:14</td><td class="done"><b>Packed</b>11:42</td><td><b>In transit</b>Tomorrow</td><td><b>Delivered</b>29 Jul</td>
      </tr></table>
      <p class="mono" style="font-size:11px;color:#747b85">Tracking: 940011189956000000000000000000000000000009481</p>
    </div>
    <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    static let dashboardHTML = #"""
    <style>
      .dash { --ink:#16181d; --muted:#66707d; --line:#dfe3e8; --card:#fff; max-width:900px; margin:auto; padding:28px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:var(--ink); }
      .dash-header { display:flex; align-items:flex-end; justify-content:space-between; gap:18px; margin-bottom:22px; }
      .dash h1 { margin:0; font-size:clamp(26px,5vw,44px); line-height:1; letter-spacing:-.045em; }
      .pill { display:inline-flex; align-items:center; gap:7px; padding:7px 10px; border:1px solid var(--line); border-radius:999px; font-size:12px; white-space:nowrap; }
      .dot { width:7px; height:7px; border-radius:50%; background:#26a269; box-shadow:0 0 0 4px rgba(38,162,105,.12); }
      .grid { display:grid; grid-template-columns:repeat(12,minmax(0,1fr)); gap:12px; }
      .card { grid-column:span 4; min-width:0; padding:18px; border:1px solid var(--line); border-radius:15px; background:var(--card); }
      .card.wide { grid-column:span 8; } .card.full { grid-column:1/-1; }
      .label { color:var(--muted); font-size:12px; } .value { margin-top:7px; font-size:28px; font-weight:800; letter-spacing:-.04em; }
      .delta { color:#167b4b; font-size:12px; font-weight:700; }
      .bar { display:flex; align-items:flex-end; height:84px; gap:6px; margin-top:14px; }
      .bar i { flex:1; min-width:3px; border-radius:4px 4px 1px 1px; background:linear-gradient(#3d4653,#9aa3ae); }
      .matrix { width:100%; border-collapse:collapse; margin-top:12px; font-size:12px; }
      .matrix th,.matrix td { padding:9px 8px; border-bottom:1px solid var(--line); text-align:right; white-space:nowrap; }
      .matrix th:first-child,.matrix td:first-child { text-align:left; position:sticky; left:0; background:var(--card); }
      @supports (text-wrap:balance) { .dash h1 { text-wrap:balance; } }
      @media (max-width:620px) { .dash { padding:16px; } .dash-header { display:block; } .pill { margin-top:14px; } .card,.card.wide { grid-column:1/-1; } }
      @media (prefers-color-scheme:dark) { .dash { --ink:#f3f4f6; --muted:#adb4be; --line:#383d44; --card:#1d2024; } }
    </style>
    <div class="dash">
      <div class="dash-header"><div><p class="label">WEEK 30 / PRODUCT HEALTH</p><h1>Calm systems, fast loops</h1></div><span class="pill"><i class="dot"></i>All systems nominal</span></div>
      <div class="grid">
        <div class="card"><span class="label">Messages triaged</span><div class="value">1,284</div><span class="delta">↑ 18.4%</span></div>
        <div class="card"><span class="label">Median open</span><div class="value">23ms</div><span class="delta">↓ 11ms</span></div>
        <div class="card"><span class="label">Focus sessions</span><div class="value">37</div><span class="delta">↑ 6</span></div>
        <div class="card wide"><span class="label">Seven-day activity</span><div class="bar"><i style="height:34%"></i><i style="height:56%"></i><i style="height:44%"></i><i style="height:78%"></i><i style="height:66%"></i><i style="height:92%"></i><i style="height:71%"></i></div></div>
        <div class="card"><span class="label">Queue composition</span><ul><li>Priority 18%</li><li>Updates 42%</li><li>Personal 40%</li></ul></div>
        <div class="card full"><span class="label">Regional detail</span><table class="matrix"><tr><th>Region</th><th>Opened</th><th>Replied</th><th>Archived</th><th>Median latency</th></tr><tr><td>Europe</td><td>4,108</td><td>892</td><td>3,044</td><td>21ms</td></tr><tr><td>Americas</td><td>3,674</td><td>741</td><td>2,806</td><td>25ms</td></tr><tr><td>Asia Pacific</td><td>2,987</td><td>664</td><td>2,211</td><td>24ms</td></tr></table></div>
      </div>
    </div>
    <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    static let internationalHTML = #"""
    <style>
      .world { max-width:760px; margin:auto; padding:28px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; line-height:1.6; color:#1b1d21; }
      .world section { margin:0 0 16px; padding:18px; border:1px solid #dfe3e8; border-radius:14px; overflow-wrap:anywhere; }
      .world h2 { margin:0 0 8px; font-size:17px; } .world p { margin:6px 0; }
      .world .rtl { direction:rtl; text-align:start; border-inline-start:5px solid #7b61a8; }
      .world .cjk { line-break:strict; word-break:normal; } .world ruby rt { color:#737b86; font-size:.62em; }
      .world pre { margin:0; padding:14px; overflow:auto; background:#f2f4f6; border-radius:10px; tab-size:4; font:12px/1.55 ui-monospace,SFMono-Regular,Menlo,monospace; }
      .world .token { display:inline-block; max-width:100%; padding:4px 8px; background:#f2f4f6; border-radius:6px; font-family:ui-monospace,SFMono-Regular,Menlo,monospace; overflow-wrap:anywhere; }
      @media (max-width:520px) { .world { padding:12px; } .world section { padding:14px; } }
      @media (prefers-color-scheme:dark) { .world { color:#f1f2f4; } .world section { border-color:#3b4047; } .world pre,.world .token { background:#24272b; } }
    </style>
    <div class="world">
      <h1>One layout, many writing systems 🌍</h1>
      <div><h2>Bidirectional text</h2><p>Invoice <span dir="ltr">INV-2048</span> — שלום Jordan, העדכון מוכן לבדיקה.</p><p class="rtl" lang="ar" dir="rtl">مرحبًا، هذه رسالة طويلة لاختبار المحاذاة وعلامات الترقيم والأرقام <span dir="ltr">2026-07-26</span> داخل واجهة من اليمين إلى اليسار.</p></div>
      <div class="cjk" lang="ja"><h2>日本語と中文</h2><p>静かな受信箱は、長い文章でも自然な改行と読みやすい行間を保つ必要があります。</p><p lang="zh-Hans">复杂邮件需要在窄窗口中保持清晰，同时正确处理标点、数字 123,456.78 和英文 product-name。</p></div>
      <div><h2>Emoji and combining marks</h2><p>👨🏽‍💻 🧑‍🚀 🇮🇱 🇯🇵 ❤️‍🔥 — café, naïve, coöperate, S̴w̴i̴f̴t̴M̴a̴i̴l̴.</p><span class="token">opaque-token_01HZY7R5D8M6T4Q2P0N9K7J5H3G1F_EXTRALONGWITHOUTSPACES</span></div>
      <div><h2>Preformatted payload</h2><pre><code>{
        "event": "message.rendered",
        "dimensions": ["rtl", "cjk", "emoji", "overflow"],
        "safe": true
      }</code></pre></div>
    </div>
    <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let quoteChainOpeningHTML = #"""
    <div style="font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;line-height:1.6">
      <p>Can we keep the comparison table and the annotated timeline in the final mail?</p>
      <table style="border-collapse:collapse;width:100%;max-width:620px">
        <tr><th style="padding:9px;border:1px solid #bbb;text-align:left">Surface</th><th style="padding:9px;border:1px solid #bbb;text-align:left">Expected</th></tr>
        <tr><td style="padding:9px;border:1px solid #bbb">Reading pane</td><td style="padding:9px;border:1px solid #bbb">History collapsed</td></tr>
        <tr><td style="padding:9px;border:1px solid #bbb">Inline reply</td><td style="padding:9px;border:1px solid #bbb">Rich quote available on demand</td></tr>
      </table>
      <p>— Rowan</p>
    </div>
    <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    private static let quoteChainMiddleHTML = #"""
    <div style="font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;line-height:1.6">
      <p>Yes. I tightened the table and added a mobile treatment. The quoted history below intentionally mixes Gmail and Outlook structures.</p>
      <div class="gmail_quote">
        <div>On 26 Jul 2026, at 14:02, Rowan Ellis wrote:</div>
        <blockquote type="cite" style="margin:8px 0 0 .8ex;border-left:2px solid #aeb4bd;padding-left:14px">
          <p>Can we keep the comparison table and the annotated timeline in the final mail?</p>
          <table style="border-collapse:collapse;width:100%"><tr><td style="padding:8px;border:1px solid #bbb">Reading pane</td><td style="padding:8px;border:1px solid #bbb">History collapsed</td></tr></table>
        </blockquote>
      </div>
    </div>
    <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    static let quoteChainLatestHTML = #"""
    <style>
      .reply-note { font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; line-height:1.62; }
      .reply-note .callout { margin:14px 0; padding:14px 16px; border-inline-start:4px solid #27845c; background:rgba(39,132,92,.08); border-radius:0 10px 10px 0; }
      .reply-note blockquote { color:#545c66; }
      @media (prefers-color-scheme:dark) { .reply-note blockquote { color:#b7bec7; } }
    </style>
    <div class="reply-note">
      <p><strong>Perfect.</strong> The inline reply should sit directly beneath this whole conversation, and expanding the quote should retain the table—not flatten it into text.</p>
      <div class="callout">Acceptance check: press <kbd>R</kbd>, type immediately, then expand the rich quote.</div>
      <div class="gmail_quote">
        <div>On Sat, Jul 26, 2026 at 2:21 PM Demo User &lt;\#(PreviewMailState.accountEmail)&gt; wrote:</div>
        <blockquote type="cite" style="margin:8px 0 0 .8ex;border-left:2px solid #aeb4bd;padding-left:14px">
          <p>Yes. I tightened the table and added a mobile treatment.</p>
          <div id="divRplyFwdMsg"><hr><b>From:</b> Rowan Ellis<br><b>Sent:</b> Saturday, July 26, 2026 2:02 PM<br><b>Subject:</b> HTML Lab · Deep quoted conversation</div>
          <blockquote><p>Can we keep the comparison table and the annotated timeline in the final mail?</p></blockquote>
        </blockquote>
      </div>
    </div>
    <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#

    static let oversizedCampaignHTML = #"""
    <style>
      .campaign-viewport { width:100%; overflow:hidden; background:#e9edf2; padding:24px 0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:#17191d; }
      .campaign-fixed { width:980px; max-width:calc(100% - 24px); margin:auto; background:#fff; border:1px solid #d9dde3; }
      .campaign-hero { min-height:280px; padding:52px; background:radial-gradient(circle at 82% 16%,rgba(255,255,255,.55),transparent 24%),linear-gradient(120deg,#d7dce4,#8d98a8); }
      .campaign-hero h1 { max-width:620px; margin:0; font-size:52px; line-height:.96; letter-spacing:-.055em; }
      .campaign-columns { display:flex; gap:1px; background:#d9dde3; border-top:1px solid #d9dde3; }
      .campaign-columns .campaign-column { flex:1; min-width:0; padding:30px; background:#fff; }
      .campaign-columns h2 { margin-top:0; } .campaign-columns p { line-height:1.65; }
      .local-art { display:block; width:1200px; max-width:100%; height:54px; object-fit:cover; image-rendering:auto; background:#2d333c; }
      .edge-case { margin-inline:-18px; padding-inline:18px; border-block:1px dashed #aab1bb; overflow-wrap:anywhere; }
      @media (max-width:620px) { .campaign-hero { min-height:auto; padding:32px 22px; } .campaign-hero h1 { font-size:38px; } .campaign-columns { display:block; } .campaign-columns .campaign-column+.campaign-column { border-top:1px solid #d9dde3; } }
      @media (prefers-color-scheme:dark) { .campaign-viewport { background:#111315; color:#f2f3f5; } .campaign-fixed,.campaign-columns .campaign-column { background:#1c1f23; border-color:#383d44; } .campaign-columns { background:#383d44; border-color:#383d44; } }
    </style>
    <div class="campaign-viewport">
      <div class="campaign-fixed">
        <div class="campaign-hero"><p style="text-transform:uppercase;letter-spacing:.16em;font-size:11px">Layout stress / local-only</p><h1>A deliberately oversized campaign that must never escape the conversation pane.</h1></div>
        <img class="local-art" alt="Local image test strip" src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=">
        <div class="campaign-columns">
          <div class="campaign-column"><h2>Fixed meets fluid</h2><p>The authored width is 980px, the image claims 1200px, and the host still needs one calm vertical scroll surface.</p></div>
          <div class="campaign-column"><h2>Long-form height</h2><p>Repeated blocks make resize observation, remounting, and reply placement visible without any network or asynchronous asset.</p><p class="edge-case">edge_case_token_ABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789_abcdefghijklmnopqrstuvwxyz</p></div>
          <div class="campaign-column"><h2>Logical CSS</h2><p>Inline and block properties exercise bidirectional-safe spacing while the narrow breakpoint replaces columns with stacked sections.</p></div>
        </div>
      </div>
    </div>
    <!-- SWIFTMAIL_DEBUG_PREVIEW_DATA_MUST_NOT_SHIP -->
    """#
}
#endif
