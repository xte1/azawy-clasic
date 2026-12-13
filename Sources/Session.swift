import WebKit

/// يحفظ جلسات تسجيل الدخول (الكوكيز) ويرجعها عند فتح التطبيق مرة ثانية
final class SessionStore {
    static let shared = SessionStore()
    private var restored = false
    private var waiting: [() -> Void] = []

    private var store: WKHTTPCookieStore { WKWebsiteDataStore.default().httpCookieStore }

    /// WKWebsiteDataStore.default() يحفظ بيانات المواقع والجلسات بشكل دائم وآمن
    /// داخل مساحة WebKit؛ لا ننسخ رموز الجلسات إلى UserDefaults ولا نمدد صلاحيتها.
    func whenReady(_ block: @escaping () -> Void) {
        if restored { block() } else { waiting.append(block) }
    }

    func restore() {
        store.getAllCookies { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.restored else { return }
                self.restored = true
                let blocks = self.waiting
                self.waiting.removeAll()
                blocks.forEach { $0() }
            }
        }
    }

    /// بيانات تسجيل الدخول تحفظها WebKit تلقائياً في مخزنها الدائم.
    func save() { }
    func saveSoon() { }

}
