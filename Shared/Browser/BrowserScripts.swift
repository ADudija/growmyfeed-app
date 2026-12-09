import Foundation

/// The scripts that run inside the research browser. One place to update when a site changes.
public enum BrowserScripts {
    public static func literal(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Installed in every page before it loads: the page believes it is visible, and (TikTok) copies of the
    /// data answers it loads are kept so trends can be read from them.
    public static let helpers = """
    (function () {
      if (window.__gmf) return;
      try {
        Object.defineProperty(document, 'visibilityState', { get: () => 'visible' });
        Object.defineProperty(document, 'hidden', { get: () => false });
      } catch (e) {}
      const captured = [];
      const host = location.hostname;
      if (host.endsWith('tiktok.com') || host.endsWith('instagram.com')) {
        const keep = t => { if (t && (t.includes('playCount') || t.includes('diggCount') || t.includes('carousel_media')) && captured.length < 30) captured.push(t.slice(0, 3000000)); };
        const of = window.fetch;
        window.fetch = async function () {
          const r = await of.apply(this, arguments);
          try { r.clone().text().then(keep).catch(() => {}); } catch (e) {}
          return r;
        };
        const send = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.send = function () {
          this.addEventListener('load', () => { try { if (typeof this.responseText === 'string') keep(this.responseText); } catch (e) {} });
          return send.apply(this, arguments);
        };
      }
      window.__gmf = { captured: () => captured.slice() };
    })();
    """

    public static let capturedData = "return JSON.stringify(window.__gmf ? window.__gmf.captured() : []);"

    /// Scrolls so the page loads more results.
    public static let scroll = "window.scrollBy(0, 1400); return true;"

    /// The page's own embedded data (TikTok), as text.
    public static let embeddedData = """
        const s = document.getElementById('__UNIVERSAL_DATA_FOR_REHYDRATION__') || document.getElementById('SIGI_STATE');
        return s ? s.textContent : '';
        """

    /// Best-effort name of the signed-in account.
    public static func handle(_ p: PostPlatform) -> String {
        switch p {
        case .instagram:
            return """
            try {
              const r = await fetch('/api/v1/accounts/current_user/?edit=true', { headers: { 'X-IG-App-ID': '936619743392459' }, credentials: 'include' });
              const j = await r.json();
              return (j.user && j.user.username) || '';
            } catch (e) { return ''; }
            """
        case .tiktok:
            return """
            try {
              const s = document.getElementById('__UNIVERSAL_DATA_FOR_REHYDRATION__');
              const j = s ? JSON.parse(s.textContent) : null;
              const ctx = j && j.__DEFAULT_SCOPE__ && j.__DEFAULT_SCOPE__['webapp.app-context'];
              return (ctx && ctx.user && (ctx.user.uniqueId || ctx.user.nickName)) || '';
            } catch (e) { return ''; }
            """
        }
    }
}
