import SceneKit
import UIKit
import WebKit
import AVFoundation

// MARK: - نافذة المتصفح

final class BrowserWindow: FloatingWindow, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView

    // واتساب ويب وتيليجرام وغيرها ترفض متصفح الهاتف وتطلب متصفح الكمبيوتر
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    /// false = كل المواقع تُعرض داخل مشهد الواقع الافتراضي (نافذة ثلاثية الأبعاد).
    /// true = المواقع المعلّمة live تُفتح كطبقة شاشة كاملة فوق كل شيء مع زر "إغلاق".
    private static let liveOverlayEnabled = false
    private static let portraitSize = CGSize(width: 430, height: 800)
    private static let landscapeSize = CGSize(width: 1000, height: 640)

    private static func meters(for size: CGSize) -> CGSize {
        CGSize(width: size.width * 0.00116, height: size.height * 0.00116)
    }

    /// يمنع كيبورد الهاتف ويبقي الفيديو داخل الصفحة
    private static let pageScript = #"""
    (function(){
      var sel='input,textarea,[contenteditable]';
      function fix(e){ if(e&&e.setAttribute){ e.setAttribute('inputmode','none'); } }
      function inline(v){ v.setAttribute('playsinline',''); v.setAttribute('webkit-playsinline',''); }
      function scan(){
        document.querySelectorAll(sel).forEach(fix);
        document.querySelectorAll('video').forEach(inline);
      }
      document.addEventListener('focusin',function(ev){ fix(ev.composedPath()[0]); },true);
      new MutationObserver(scan).observe(document,{childList:true,subtree:true});
      scan();
    })();
    """#

    /// أدوات التحكم: ضغط ولمس وتمرير وسحب حقيقي الشكل (تيك توك وغيره يحتاجون أحداث لمس لا مجرد click)
    private static let toolsScript = #"""
    (function(){
      if(window.__azy) return;
      var A = window.__azy = {};
      var acc = 0, lastFlip = 0;

      function mouseLike(el, type, x, y, ctor, extra){
        var down = (type.indexOf('down') >= 0);
        var o = {bubbles:true, cancelable:true, composed:true, view:window,
                 clientX:x, clientY:y, screenX:x, screenY:y, button:0, buttons:down?1:0, detail:1};
        if(extra){ for(var k in extra){ o[k] = extra[k]; } }
        try{
          var C = ctor || window.MouseEvent;
          return el.dispatchEvent(new C(type, o));
        }catch(err){ return true; }
      }

      function touch(type, el, x, y){
        var ending = (type === 'touchend' || type === 'touchcancel');
        try{
          if(typeof Touch === 'function' && typeof TouchEvent === 'function'){
            var t = new Touch({identifier:7, target:el, clientX:x, clientY:y, screenX:x, screenY:y,
                               pageX:x+window.pageXOffset, pageY:y+window.pageYOffset,
                               radiusX:2, radiusY:2, force:1});
            var list = ending ? [] : [t];
            return el.dispatchEvent(new TouchEvent(type, {bubbles:true, cancelable:true, composed:true,
                   view:window, touches:list, targetTouches:list, changedTouches:[t]}));
          }
        }catch(e1){}
        try{
          if(document.createTouch && document.createTouchList){
            var t2 = document.createTouch(window, el, 7, x, y, x, y);
            var one = document.createTouchList(t2), none = document.createTouchList();
            var ev = document.createEvent('TouchEvent');
            ev.initTouchEvent(type, true, true, window, 1, x, y, x, y, false, false, false, false,
                              ending ? none : one, ending ? none : one, one, 1, 0);
            return el.dispatchEvent(ev);
          }
        }catch(e2){}
        return true;
      }

      // العنصر الحقيقي تحت النقطة حتى داخل shadow DOM وiframe من نفس الموقع
      function deepAt(x, y){
        var el = document.elementFromPoint(x, y);
        var guard = 0;
        while(el && guard++ < 8){
          var inner = null;
          try{
            if(el.shadowRoot){ inner = el.shadowRoot.elementFromPoint(x, y); }
            else if(el.tagName === 'IFRAME' && el.contentDocument){
              var r = el.getBoundingClientRect();
              inner = el.contentDocument.elementFromPoint(x - r.left, y - r.top);
            }
          }catch(e){}
          if(!inner || inner === el) break;
          el = inner;
        }
        return el;
      }

      // ضغطة كاملة. ترجع 1 إذا كانت على حقل إدخال
      // desk = موقع بوضع الكمبيوتر: تسلسل ماوس حقيقي (بدون أحداث لمس) كما يفعل المتصفح
      A.tap = function(x, y, desk){
        var el = deepAt(x, y);
        if(!el) return 0;
        var field = el.closest ? el.closest('input,textarea,[contenteditable=""],[contenteditable="true"]') : null;
        var PE = window.PointerEvent;
        if(desk){
          var pm = {pointerId:1, pointerType:'mouse', isPrimary:true, width:1, height:1, pressure:0};
          var pd = {pointerId:1, pointerType:'mouse', isPrimary:true, width:1, height:1, pressure:0.5};
          mouseLike(el, 'pointerover', x, y, PE, pm);
          mouseLike(el, 'mouseover', x, y);
          mouseLike(el, 'pointermove', x, y, PE, pm);
          mouseLike(el, 'mousemove', x, y);
          mouseLike(el, 'pointerdown', x, y, PE, pd);
          mouseLike(el, 'mousedown', x, y);
          try{
            if(field){ field.setAttribute('inputmode', 'none'); field.focus(); }
            else if(el.focus){ el.focus({preventScroll:true}); }
          }catch(e0){}
          mouseLike(el, 'pointerup', x, y, PE, pm);
          mouseLike(el, 'mouseup', x, y);
          mouseLike(el, 'click', x, y);
          return field ? 1 : 0;
        }
        var pe = {pointerId:7, pointerType:'touch', isPrimary:true, width:2, height:2, pressure:0.5};
        mouseLike(el, 'pointerover', x, y, PE, pe);
        mouseLike(el, 'pointerdown', x, y, PE, pe);
        touch('touchstart', el, x, y);
        mouseLike(el, 'pointerup', x, y, PE, pe);
        var ok = touch('touchend', el, x, y);
        if(ok !== false){
          mouseLike(el, 'mouseover', x, y);
          mouseLike(el, 'mousemove', x, y);
          mouseLike(el, 'mousedown', x, y);
          if(field){ field.setAttribute('inputmode', 'none'); field.focus(); }
          mouseLike(el, 'mouseup', x, y);
          mouseLike(el, 'click', x, y);
        }
        if(field){ try{ field.focus(); }catch(e){} return 1; }
        return 0;
      };

      // تقريب/تبعيد بإصبعين: أولاً كحدث ctrl+عجلة (الخرائط وغيرها)، وإن لم تستجب الصفحة نكبّرها بـ zoom
      A.zoomLevel = 1;
      A.zoom = function(x, y, f){
        if(!(f > 0)) return;
        var el = deepAt(x, y) || document.body;
        var handled = false;
        try{
          var ev = new WheelEvent('wheel', {bubbles:true, cancelable:true, composed:true, ctrlKey:true,
            deltaY:-Math.log(f) * 300, deltaMode:0, clientX:x, clientY:y, view:window});
          handled = !el.dispatchEvent(ev);
        }catch(e){}
        if(handled) return;
        var old = A.zoomLevel || 1;
        var z = Math.min(3, Math.max(0.5, old * f));
        var k = z / old;
        var sx = window.pageXOffset + x, sy = window.pageYOffset + y;
        A.zoomLevel = z;
        document.documentElement.style.zoom = z;
        window.scrollTo(sx * k - x, sy * k - y);
      };

      A.swipe = function(d){
        var w = innerWidth, h = innerHeight, x = w / 2;
        var y0 = h * (d > 0 ? 0.75 : 0.25), y1 = h * (d > 0 ? 0.25 : 0.75);
        var el = document.elementFromPoint(x, h / 2) || document.body;
        var PE = window.PointerEvent;
        var pe = {pointerId:8, pointerType:'touch', isPrimary:true, pressure:0.5};
        mouseLike(el, 'pointerdown', x, y0, PE, pe);
        touch('touchstart', el, x, y0);
        var i = 0, n = 8;
        (function step(){
          i++;
          var y = y0 + (y1 - y0) * i / n;
          mouseLike(el, 'pointermove', x, y, PE, pe);
          touch('touchmove', el, x, y);
          if(i < n){ setTimeout(step, 16); }
          else {
            mouseLike(el, 'pointerup', x, y1, PE, pe);
            touch('touchend', el, x, y1);
          }
        })();
      };

      A.wheel = function(x, y, dy){
        var el = document.elementFromPoint(x, y) || document.body;
        try{
          el.dispatchEvent(new WheelEvent('wheel', {bubbles:true, cancelable:true, composed:true,
            deltaY:dy, deltaMode:0, clientX:x, clientY:y, view:window}));
        }catch(e){}
      };

      A.key = function(d){
        var k = d > 0 ? 'ArrowDown' : 'ArrowUp', c = d > 0 ? 40 : 38;
        var t = document.activeElement || document.body;
        ['keydown', 'keyup'].forEach(function(type){
          try{ t.dispatchEvent(new KeyboardEvent(type, {key:k, code:k, keyCode:c, which:c, bubbles:true})); }catch(e){}
        });
      };

      function bigScroller(){
        var best = null, area = 0;
        var els = document.querySelectorAll('div,main,section,ul');
        for(var i = 0; i < els.length; i++){
          var e = els[i];
          if(e.scrollHeight > e.clientHeight + 50 && e.clientHeight > innerHeight * 0.5){
            var o = getComputedStyle(e).overflowY;
            if(o !== 'visible'){
              var a = e.clientWidth * e.clientHeight;
              if(a > area){ best = e; area = a; }
            }
          }
        }
        return best;
      }

      function nativeScroller(x, y){
        var e = document.elementFromPoint(x, y);
        while(e && e !== document.body && e !== document.documentElement){
          var s = getComputedStyle(e);
          if(e.scrollHeight > e.clientHeight + 5 && /(auto|scroll)/.test(s.overflowY)) return e;
          if(e.scrollWidth > e.clientWidth + 5 && /(auto|scroll)/.test(s.overflowX)) return e;
          e = e.parentElement;
        }
        var d = document.scrollingElement || document.documentElement;
        return d.scrollHeight > innerHeight + 5 ? d : null;
      }

      // الفيديو التالي/السابق: ننتقل بالتمرير، وإن لم يتغير شيء نجرب السحب ثم العجلة ثم الأسهم
      A.flip = function(d, given){
        var sc = given || bigScroller() || document.scrollingElement || document.documentElement;
        var whole = (sc === document.scrollingElement || sc === document.documentElement);
        var step = whole ? innerHeight * 0.85 : sc.clientHeight;
        function sig(){
          var v = document.querySelector('video');
          return location.href + '|' + (v ? (v.currentSrc || v.src || '') : '') + '|' + sc.scrollTop;
        }
        var s0 = sig();
        try{ sc.scrollBy({top: d * step, behavior: 'smooth'}); }catch(e){ sc.scrollTop += d * step; }
        var steps = [
          function(){ A.swipe(d); },
          function(){ A.wheel(innerWidth / 2, innerHeight / 2, d * innerHeight * 0.6); },
          function(){ A.key(d); }
        ];
        var i = 0;
        (function next(){
          setTimeout(function(){
            if(sig() !== s0 || i >= steps.length) return;
            steps[i++]();
            next();
          }, i === 0 ? 650 : 750);
        })();
      };

      // سحب الإصبع على الصفحة
      A.scrollAt = function(x, y, dx, dy){
        var sc = nativeScroller(x, y);
        var now = Date.now();
        var snaps = !!sc && (getComputedStyle(sc).scrollSnapType || 'none') !== 'none';
        if(sc && !snaps){ sc.scrollBy(dx, dy); return; }
        // صفحات تتقلب مقطعاً مقطعاً (تيك توك وشبهه): نجمع السحب ثم نقلب
        if(now - lastFlip < 700){ acc = 0; return; }
        acc += dy;
        if(Math.abs(acc) > 50 && now - lastFlip > 700){
          var dir = acc > 0 ? 1 : -1;
          acc = 0; lastFlip = now;
          A.flip(dir, sc || undefined);
        }
      };

      A.enter = function(){
        var e = document.activeElement || document.body;
        var field = e.closest ? e.closest('input,textarea,[contenteditable="true"]') : e;
        var form = (field && field.form) || (e.closest ? e.closest('form') : null);
        var q = ((field && (field.value || field.innerText)) || e.value || e.textContent || '').trim();
        var href = location.href;
        var o = {key:'Enter', code:'Enter', keyCode:13, which:13, bubbles:true, cancelable:true};
        try { e.dispatchEvent(new KeyboardEvent('keydown', o)); } catch(x) {}
        try { e.dispatchEvent(new KeyboardEvent('keypress', o)); } catch(x) {}
        try { e.dispatchEvent(new KeyboardEvent('keyup', o)); } catch(x) {}
        if(form){
          try { if(form.requestSubmit) form.requestSubmit(); else form.submit(); }
          catch(x){ try { form.submit(); } catch(y){} }
        } else if(field && field.tagName === 'INPUT'){
          var root = field.closest('[role="search"],header,main') || document;
          var btn = root.querySelector('button[type="submit"],[aria-label*="Search" i],[data-e2e*="search"] button');
          if(btn) btn.click();
        }
        // fallback مخصص لبحث TikTok عند تجاهل الصفحة لحدث Enter
        if(q && /(^|\.)tiktok\.com$/.test(location.hostname)){
          setTimeout(function(){
            if(location.href === href && !/\/search/.test(location.pathname)){
              location.href = '/search?q=' + encodeURIComponent(q);
            }
          }, 650);
        }
      };
    })();
    """#

    /// يزيل طبقة "افتح التطبيق" الرمادية في تيك توك
    private static let cleanScript = #"""
    (function(){
      if(location.hostname.indexOf('tiktok.com')<0)return;
      var promo=/فتح التطبيق|افتح التطبيق|فتح تيك|Open app|Open TikTok|Get app/i;
      function clean(){
        document.querySelectorAll('div').forEach(function(e){
          var s=getComputedStyle(e);
          if(s.position!=='fixed'||e.querySelector('video,input'))return;
          var r=e.getBoundingClientRect();
          var m=s.backgroundColor.match(/rgba\([^)]*,\s*([0-9.]+)\)/);
          var dim=m&&+m[1]>0.15&&+m[1]<0.95;
          var big=r.width>innerWidth*0.9&&r.height>innerHeight*0.9;
          var text=(e.innerText||'').trim();
          if((big&&dim&&(text===''||promo.test(text)))||(text.length<200&&promo.test(text))){
            e.style.setProperty('display','none','important');
            document.body.style.overflow='auto';
          }
        });
      }
      setInterval(clean,800);
    })();
    """#

    /// يلتقط الإطار الحالي للفيديو ويعيد حالته
    private static let frameScript = #"""
    (function(){
      var best=null,area=0;
      document.querySelectorAll('video').forEach(function(v){
        var r=v.getBoundingClientRect(), a=r.width*r.height;
        if(v.readyState>=2&&v.videoWidth>0&&a>area&&r.bottom>0&&r.top<innerHeight){best=v;area=a;}
      });
      window.__best=best;
      if(!best)return null;
      var r=best.getBoundingClientRect();
      var s=Math.min(r.width/best.videoWidth,r.height/best.videoHeight);
      var w=best.videoWidth*s,h=best.videoHeight*s;
      var p=document.getElementById('movie_player');
      var out={x:r.left+(r.width-w)/2,y:r.top+(r.height-h)/2,w:w,h:h,vw:innerWidth,
               src:best.currentSrc||'',paused:best.paused,
               t:best.currentTime||0,d:isFinite(best.duration)?best.duration:0,
               q:(p&&p.getPlaybackQuality)?p.getPlaybackQuality():'',data:''};
      var c=window.__vc||(window.__vc=document.createElement('canvas'));
      var cw=Math.min(__WIDTH__,best.videoWidth), ch=Math.round(cw*best.videoHeight/best.videoWidth);
      if(c.width!==cw||c.height!==ch){c.width=cw;c.height=ch;}
      try{
        c.getContext('2d').drawImage(best,0,0,cw,ch);
        out.data=c.toDataURL('image/jpeg',0.6).split(',')[1];
      }catch(e){}
      return out;
    })()
    """#

    private(set) var desktop: Bool
    /// نافذة آيفون افتراضي: إطار + شاشة رئيسية بتطبيقاتك + زر الرئيسية
    let phone: Bool
    private var homeVisible = false
    private var homePage = 0
    private var homeAcc: CGFloat = 0
    private var bezel: Panel?
    /// صورة الصفحة الأخيرة + إطار الفيديو الأخير: يُدمجان في صورة واحدة تُعرض على نفس اللوحة المنحنية
    private var pageImage: UIImage?
    private var videoImage: UIImage?
    private var videoRect = CGRect.zero
    private let videoNode = SCNNode()
    // مشغّل آيفون للمواقع التي تمنع نقل الصورة
    private var direct: AVPlayer?
    private var directSource = ""
    private var directFailed = ""
    private var directMuted = false
    private let videoBar: Toolbar
    private let progress = Panel(meters: CGSize(width: 0.6, height: 0.045), canvas: CGSize(width: 600, height: 45))
    private var grabbing = false
    private var grabStarted = Date.distantPast
    private var theater = false
    private var playing = false
    private var duration: Double = 0
    private var videoSize = CGSize(width: 16, height: 9)
    private var progressText = ""
    private var qualityIndex = 0
    private var ticks = 0
    private var portrait = true
    private var busy = false
    /// التقاط الصفحة كلها بما فيها الفيديو (للمواقع التي تمنع نقل صورة الفيديو مثل تيك توك)
    private var useHierarchy = false
    private var videoFailures = 0
    private var bar: Toolbar?
    private weak var liveController: MainViewController?
    private var liveCloseButton: UIButton?

    private static func makeConfiguration() -> WKWebViewConfiguration {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = WKWebsiteDataStore.default() // الجلسات تبقى محفوظة
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true // نوافذ تسجيل الدخول
        let ucc = cfg.userContentController
        ucc.addUserScript(WKUserScript(source: pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: toolsScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: cleanScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        return cfg
    }

    init(url: URL?, site: Site?, configuration: WKWebViewConfiguration?, desktop: Bool,
         host: UIView, controller: MainViewController, phone: Bool = false) {
        let size = (desktop && !phone) ? BrowserWindow.landscapeSize : BrowserWindow.portraitSize
        web = WKWebView(frame: CGRect(origin: .zero, size: size),
                        configuration: configuration ?? BrowserWindow.makeConfiguration())
        self.desktop = desktop
        self.phone = phone
        videoBar = Toolbar(items: [("playpause.fill", {})])
        super.init(meters: BrowserWindow.meters(for: size), canvas: size, controller: controller)
        portrait = !desktop || phone
        useHierarchy = false // لا نلتقط WebKit إلى صورة؛ نعرض صفحات البث الأصلية مباشرة لتجنب الإطار الأسود
        liveController = (BrowserWindow.liveOverlayEnabled && site?.live == true) ? controller : nil
        // اترك WebKit يرسل User-Agent الحقيقي على الهاتف؛ User-Agent قديم وثابت
        // كان يجعل بعض المواقع (ومنها TikTok) تختار واجهة/مشغل غير متوافق.
        web.customUserAgent = desktop ? BrowserWindow.desktopUA : nil
        web.navigationDelegate = self
        web.uiDelegate = self
        if BrowserWindow.liveOverlayEnabled && site?.live == true {
            // WebKit يعرض فيديوهات البث المحمية بشكل صحيح فقط كعرض حي؛
            // drawHierarchy/takeSnapshot قد يعيدان إطاراً أسود للفيديو.
            web.frame = controller.view.bounds
            web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            web.isUserInteractionEnabled = true
            web.isOpaque = false
            web.backgroundColor = .black
            web.scrollView.backgroundColor = .black
            web.scrollView.contentInsetAdjustmentBehavior = .never
            web.scrollView.isScrollEnabled = true
            web.scrollView.bounces = true
            web.allowsBackForwardNavigationGestures = true
            controller.view.addSubview(web)
            controller.view.bringSubviewToFront(web)
            let closeButton = UIButton(type: .system)
            closeButton.setTitle("إغلاق ×", for: .normal)
            closeButton.titleLabel?.font = .boldSystemFont(ofSize: 17)
            closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.78)
            closeButton.setTitleColor(.white, for: .normal)
            closeButton.layer.cornerRadius = 12
            closeButton.frame = CGRect(x: controller.view.bounds.width - 112, y: 18, width: 96, height: 44)
            closeButton.autoresizingMask = [.flexibleLeftMargin, .flexibleBottomMargin]
            closeButton.addTarget(self, action: #selector(closeLiveOverlay), for: .touchUpInside)
            controller.view.addSubview(closeButton)
            controller.view.bringSubviewToFront(closeButton)
            liveCloseButton = closeButton
        } else {
            // بدون هذا يضيف iOS هوامش المنطقة الآمنة (الحواف/النوتش) حول الصفحة فتظهر أشرطة بيضاء أو سوداء
            web.scrollView.contentInsetAdjustmentBehavior = .never
            web.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
            web.scrollView.contentInset = .zero
            web.scrollView.insetsLayoutMarginsFromSafeArea = false
            web.insetsLayoutMarginsFromSafeArea = false
            host.insertSubview(web, at: 0) // خلف الواجهة حتى يستمر WebKit بالرسم
        }
        if let url {
            // ننتظر رجوع الجلسات المحفوظة قبل فتح الصفحة
            SessionStore.shared.whenReady { [weak self] in self?.web.load(URLRequest(url: url)) }
        }
        screen.contents = UIColor.white

        toolbar.removeFromParentNode()
        let closeItem: (String, () -> Void) = ("xmark", { [weak self] in self?.close() })
        let backItem: (String, () -> Void) = ("chevron.left", { [weak self] in
            guard let self else { return }
            if self.phone && (self.homeVisible || !self.web.canGoBack) { self.goHome() } else { _ = self.web.goBack() }
        })
        let fwdItem: (String, () -> Void) = ("chevron.right", { [weak self] in _ = self?.web.goForward() })
        let reloadItem: (String, () -> Void) = ("arrow.clockwise", { [weak self] in self?.web.reload() })
        let upItem: (String, () -> Void) = ("chevron.up", { [weak self] in self?.flip(-1) })
        let downItem: (String, () -> Void) = ("chevron.down", { [weak self] in self?.flip(1) })
        let micItem: (String, () -> Void) = ("mic.fill", { [weak self] in
            guard let self else { return }
            self.controller?.voiceInput(for: self) })
        let keyItem: (String, () -> Void) = ("keyboard", { [weak self] in
            guard let self else { return }
            self.controller?.toggleKeyboard(for: self) })
        let items: [(String, () -> Void)]
        if phone {
            items = [closeItem, ("house.fill", { [weak self] in self?.goHome() }), backItem, reloadItem,
                     upItem, downItem, micItem, keyItem]
        } else {
            items = [closeItem, backItem, fwdItem, reloadItem, upItem, downItem,
                     ("rectangle.portrait.rotate", { [weak self] in self?.rotate() }), micItem, keyItem]
        }
        let bar = Toolbar(items: items)
        bar.simdPosition = toolbar.simdPosition
        addChildNode(bar)
        self.bar = bar
        barWidth = Float(bar.meters.width)

        videoBar.set([
            ("gobackward.10", { [weak self] in self?.video("v.currentTime-=10") }),
            ("playpause.fill", { [weak self] in self?.video("v.paused?v.play():v.pause()") }),
            ("goforward.10", { [weak self] in self?.video("v.currentTime+=10") }),
            ("forward.end.fill", { [weak self] in self?.next() }),
            ("speedometer", { [weak self] in self?.video("v.playbackRate=v.playbackRate>=2?0.5:v.playbackRate+0.5") }),
            ("gearshape.fill", { [weak self] in self?.quality() }),
            ("speaker.wave.2.fill", { [weak self] in
                guard let self else { return }
                if let p = self.direct {
                    self.directMuted.toggle()
                    p.isMuted = self.directMuted
                } else {
                    self.video("v.muted=!v.muted")
                }
            }),
            ("arrow.up.left.and.arrow.down.right", { [weak self] in self?.toggleTheater() })
        ])
        [videoNode, videoBar, progress].forEach { addChildNode($0); $0.isHidden = true }
        progress.onClick = { [weak self] p in
            guard let self, self.duration > 0 else { return }
            self.video("v.currentTime=\(Double(p.x / 600) * self.duration)")
        }
        placeVideoControls()

        screen.onClick = { [weak self] p in
            guard let self else { return }
            if self.theater { self.video("v.paused?v.play():v.pause()") } else { self.tap(p) }
        }
        screen.onScroll = { [weak self] dx, dy, p in self?.scroll(dx, dy, at: p) }
        screen.onPinch = { [weak self] f, p in self?.pinch(f, at: p) }
        if phone {
            forceFlat = true
            curved = false
            setupPhone()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func rotate() {
        if theater { toggleTheater() }
        portrait.toggle()
        web.frame = CGRect(origin: .zero, size: portrait ? BrowserWindow.portraitSize : BrowserWindow.landscapeSize)
        applySize()
    }

    private func applySize() {
        if theater {
            let a = videoSize.width / max(1, videoSize.height)
            let m = a >= 1 ? CGSize(width: 1.4, height: 1.4 / a) : CGSize(width: 1.0 * a, height: 1.0)
            setSize(meters: m, canvas: CGSize(width: m.width * 700, height: m.height * 700))
        } else {
            setSize(meters: BrowserWindow.meters(for: web.bounds.size), canvas: web.bounds.size)
        }
        bar?.simdPosition = toolbar.simdPosition
        placeVideoControls()
    }

    private func placeVideoControls() {
        let top = Float(screen.meters.height / 2)
        videoBar.simdPosition = simd_float3(0, top + 0.065, 0.04)
        progress.simdPosition = simd_float3(0, top + 0.145, 0.04)
    }

    override func layout() {
        super.layout()
        videoNode.isHidden = true // يعاد وضعه مع الإطار التالي
    }

    private func toggleTheater() {
        if useHierarchy || phone { return }
        theater.toggle()
        videoImage = nil
        videoRect = .zero
        screen.contents = theater ? UIColor.black : (pageImage ?? UIColor.white)
        applySize()
    }

    /// يدمج إطار الفيديو داخل صورة الصفحة نفسها، فيُعرض الاثنان على نفس اللوحة المنحنية
    /// بنفس الحواف المدورة (بدل طبقة فيديو منفصلة ملصوقة فوق الصفحة)
    private func compose() {
        guard let page = pageImage else { return }
        guard let v = videoImage, !videoRect.isEmpty, !theater else { screen.contents = page; return }
        let k = page.size.width / max(1, web.bounds.width)
        let f = UIGraphicsImageRendererFormat()
        f.scale = page.scale
        f.opaque = true
        let image = UIGraphicsImageRenderer(size: page.size, format: f).image { _ in
            page.draw(in: CGRect(origin: .zero, size: page.size))
            v.draw(in: CGRect(x: videoRect.minX * k, y: videoRect.minY * k,
                              width: videoRect.width * k, height: videoRect.height * k))
        }
        screen.contents = image
    }

    private func clearVideoOverlay() {
        guard videoImage != nil else { return }
        videoImage = nil
        videoRect = .zero
        compose()
    }

    /// تستدعى 20 مرة في الثانية
    func refresh() {
        ticks += 1
        if liveController != nil { return }
        if phone && homeVisible { return }
        if useHierarchy {
            // التقاط الصفحة مكلف؛ 12 إطاراً/ثانية كافٍ للعرض داخل نافذة الواقع المختلط
            captureHierarchy()
            return
        }
        grabVideo()
        // أثناء تشغيل الفيديو نقلل لقطات الصفحة لتخفيف الحمل
        guard !theater, !busy, ticks % (playing ? 30 : 2) == 0 else { return }
        busy = true
        let cfg = WKSnapshotConfiguration()
        cfg.afterScreenUpdates = false
        cfg.snapshotWidth = NSNumber(value: Double(web.bounds.width))
        web.takeSnapshot(with: cfg) { [weak self] image, _ in
            if let image, self?.theater == false, self?.useHierarchy == false {
                self?.pageImage = image
                self?.compose()
            }
            self?.busy = false
        }
    }

    /// لقطة للصفحة كلها (تشمل الفيديو لأنها تُرسم كما تظهر على الشاشة)
    private func captureHierarchy() {
        let size = web.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let f = UIGraphicsImageRendererFormat()
        // لا تخفّض لقطة الصفحة إلى دقة 1x؛ شاشة العرض كانت تفقد التفاصيل.
        f.scale = 1.5
        f.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: f).image { _ in
            _ = web.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
        }
        screen.contents = image
    }

    private func enterHierarchyMode() {
        useHierarchy = true
        videoNode.isHidden = true
        videoBar.isHidden = true
        progress.isHidden = true
        playing = false
        if theater { theater = false; applySize() }
        stopDirect()
        video("v.muted=false")
    }

    private func grabVideo() {
        if grabbing {
            // إن علّق الطلب السابق لا نبقى منتظرين إلى الأبد (كان يسبب تجمّد الصورة)
            if Date().timeIntervalSince(grabStarted) > 2 { grabbing = false } else { return }
        }
        grabbing = true
        grabStarted = Date()
        let script = BrowserWindow.frameScript.replacingOccurrences(of: "__WIDTH__", with: theater ? "640" : "426")
        web.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self else { return }
            self.grabbing = false
            self.show(result as? [String: Any])
        }
    }

    private func show(_ d: [String: Any]?) {
        guard !useHierarchy else { return }
        guard let d,
              let x = d["x"] as? Double, let y = d["y"] as? Double,
              let w = d["w"] as? Double, let h = d["h"] as? Double,
              let vw = d["vw"] as? Double, vw > 0, w > 1, h > 1 else {
            playing = false
            videoFailures = 0
            videoNode.isHidden = true
            clearVideoOverlay()
            videoBar.isHidden = !theater
            progress.isHidden = true
            stopDirect()
            return
        }
        let time = d["t"] as? Double ?? 0
        duration = d["d"] as? Double ?? 0
        videoSize = CGSize(width: w, height: h)
        videoBar.isHidden = false
        progress.isHidden = false
        drawProgress(time, d["q"] as? String ?? "")

        let source = d["src"] as? String ?? ""
        var content: Any?
        if let b64 = d["data"] as? String, !b64.isEmpty,
           let data = Data(base64Encoded: b64), let img = UIImage(data: data) {
            stopDirect()
            videoFailures = 0
            content = img
        } else if source.hasPrefix("http"), source != directFailed {
            if source != directSource { startDirect(source, at: time) }
            if let p = direct {
                syncDirect(p, time: time, paused: d["paused"] as? Bool ?? false)
                content = p
            }
        }
        guard let content else {
            videoNode.isHidden = true
            // فيديو ظاهر لكن لا يمكن نقل صورته: نعرض الصفحة كاملة مع الفيديو
            videoFailures += 1
            if videoFailures > 10 { enterHierarchyMode() }
            return
        }
        playing = true
        if let img = content as? UIImage {
            videoNode.isHidden = true
            if theater {
                // ملء الشاشة: الإطار يُعرض على نفس اللوحة (منحنية ومدورة الحواف)
                screen.contents = img
            } else {
                let kk = Double(web.bounds.width) / vw
                let r = CGRect(x: x * kk, y: y * kk, width: w * kk, height: h * kk)
                let inside = r.intersection(web.bounds)
                if inside.isNull || inside.height < r.height * 0.6 {
                    clearVideoOverlay()
                } else {
                    videoImage = img
                    videoRect = r
                    compose()
                }
            }
            return
        }
        let k = Double(web.bounds.width) / vw
        var rect = CGRect(x: x * k, y: y * k, width: w * k, height: h * k)
        if theater {
            rect = CGRect(origin: .zero, size: screen.canvas)
        } else {
            // نعرض الفيديو إذا كان معظمه ظاهراً
            let inside = rect.intersection(web.bounds)
            if inside.isNull || inside.height < rect.height * 0.6 {
                videoNode.isHidden = true
                direct?.pause()
                return
            }
            if direct != nil { rect = inside }
        }
        let mx = screen.meters.width / screen.canvas.width
        let my = screen.meters.height / screen.canvas.height
        let size = CGSize(width: rect.width * mx, height: rect.height * my)
        let key = "\(Int(rect.minX)),\(Int(size.width * 1000)),\(Int(size.height * 1000)),\(curved)"
        if videoNode.name != key {
            videoNode.name = key
            let g = Panel.mesh(size: size, radius: curved ? 1.4 : 0,
                               centerX: rect.midX * mx - screen.meters.width / 2)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.isDoubleSided = true
            g.materials = [m]
            videoNode.geometry = g
        }
        videoNode.position = SCNVector3(0, Float(screen.meters.height / 2 - rect.midY * my), 0.004)
        if let img = content as? UIImage {
            videoNode.geometry?.firstMaterial?.diffuse.contents = img
        } else if let p = content as? AVPlayer,
                  (videoNode.geometry?.firstMaterial?.diffuse.contents as AnyObject?) !== p {
            videoNode.geometry?.firstMaterial?.diffuse.contents = p
        }
        videoNode.isHidden = false
    }

    private func startDirect(_ source: String, at time: Double) {
        stopDirect()
        directSource = source
        guard let url = URL(string: source) else { return }
        web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, self.directSource == source, self.direct == nil else { return }
            let headers = ["Referer": self.web.url?.absoluteString ?? "",
                           "User-Agent": self.web.customUserAgent ?? ""]
            let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies,
                                                       "AVURLAssetHTTPHeaderFieldsKey": headers])
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            p.isMuted = self.directMuted
            p.seek(to: CMTime(seconds: time, preferredTimescale: 600))
            self.direct = p
        }
    }

    private func syncDirect(_ p: AVPlayer, time: Double, paused: Bool) {
        if p.currentItem?.status == .failed {
            directFailed = directSource
            stopDirect()
            video("v.muted=false")
            return
        }
        guard p.currentItem?.status == .readyToPlay else { return }
        video("v.muted=true") // الصوت من مشغّل آيفون
        if paused {
            p.pause()
        } else {
            if abs(p.currentTime().seconds - time) > 1.5 {
                p.seek(to: CMTime(seconds: time, preferredTimescale: 600))
            }
            if p.timeControlStatus == .paused { p.play() }
        }
    }

    private func stopDirect() {
        direct?.pause()
        direct = nil
        directSource = ""
    }

    private func drawProgress(_ time: Double, _ q: String) {
        func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
        let names = ["small": "240p", "medium": "360p", "large": "480p", "hd720": "720p", "hd1080": "1080p"]
        let label = "\(clock(time)) / \(clock(duration))  \(names[q] ?? "")"
        if label == progressText { return }
        progressText = label
        let fraction = duration > 0 ? CGFloat(min(1, time / duration)) : 0
        progress.draw { _, size in
            UIKitDraw.glass(CGRect(origin: .zero, size: size), 22)
            UIKitDraw.rounded(CGRect(x: 0, y: 35, width: max(8, size.width * fraction), height: 8), 4, .systemRed)
            UIKitDraw.text(label, in: CGRect(x: 0, y: 0, width: size.width, height: 34), size: 22)
        }
    }

    /// تنفيذ أمر على الفيديو الحالي
    private func video(_ command: String) {
        js("(function(){var v=window.__best||document.querySelector('video');if(v){\(command)}})()")
    }

    private func quality() {
        let levels = ["large", "hd720", "hd1080", "medium"]
        let q = levels[qualityIndex % levels.count]
        qualityIndex += 1
        js("(function(){var p=document.getElementById('movie_player');if(p&&p.setPlaybackQualityRange){p.setPlaybackQualityRange('\(q)','\(q)');}})()")
    }

    private func next() {
        js("""
        (function(){
          var b=document.querySelector('.ytp-next-button,[aria-label="Next video"],[aria-label="الفيديو التالي"]');
          if(b){b.click();return;}
          var cur=new URLSearchParams(location.search).get('v');
          var a=Array.from(document.querySelectorAll('a[href*="/watch?v="]')).find(function(l){
            return new URL(l.href).searchParams.get('v')!==cur;});
          if(a){a.click();}
        })()
        """)
    }

    /// الصفحة/المقطع التالي أو السابق (تيك توك وغيره)
    private func flip(_ direction: Int) {
        js("window.__azy&&window.__azy.flip(\(direction))")
    }

    // MARK: - الآيفون الافتراضي

    private func setupPhone() {
        let screenSize = BrowserWindow.portraitSize
        let pad: CGFloat = 26
        let outer = CGSize(width: screenSize.width + pad * 2, height: screenSize.height + pad * 2)
        let frame = Panel(meters: BrowserWindow.meters(for: outer), canvas: outer)
        frame.draw { _, s in UIKitDraw.glass(CGRect(origin: .zero, size: s), 74) }
        frame.simdPosition = simd_float3(0, 0, -0.004)
        // الإمساك بإطار الجهاز يحرّكه
        frame.onDragBegan = { [weak self] ray in self?.beginMove(ray, relative: true) }
        frame.onDrag = { [weak self] ray in self?.continueMove(ray, lift: 0) }

        let m = BrowserWindow.meters(for: screenSize)
        let island = Panel(meters: CGSize(width: 0.14, height: 0.04), canvas: CGSize(width: 120, height: 34))
        island.draw { _, s in UIKitDraw.rounded(CGRect(origin: .zero, size: s), 17, .black) }
        island.simdPosition = simd_float3(0, Float(m.height / 2) - 0.03, 0.004)

        let indicator = Panel(meters: CGSize(width: 0.2, height: 0.04), canvas: CGSize(width: 172, height: 34))
        indicator.draw { _, s in UIKitDraw.rounded(CGRect(x: 24, y: 13, width: s.width - 48, height: 8), 4, UIColor(white: 1, alpha: 0.85)) }
        indicator.simdPosition = simd_float3(0, -Float(m.height / 2) + 0.03, 0.004)
        indicator.onClick = { [weak self] _ in self?.goHome() }

        [frame, island, indicator].forEach { addChildNode($0) }
        bezel = frame
        drawHome()
    }

    /// الشاشة الرئيسية: تطبيقاتك بنفس الأيقونات + شريط سفلي
    private func drawHome() {
        guard phone else { return }
        homeVisible = true
        let size = BrowserWindow.portraitSize
        let apps = sites.filter { !$0.phone && !$0.tiktokMonitor }
        let perPage = 20
        let pages = max(1, (apps.count + perPage - 1) / perPage)
        homePage = ((homePage % pages) + pages) % pages
        let slice = Array(apps.dropFirst(homePage * perPage).prefix(perPage))
        let dock = ["whatsapp", "telegram", "instagram", "google"].compactMap { n in apps.first { $0.icon == n } }
        var spots: [Hotspot] = []
        let page = homePage

        screen.draw { ctx, canvas in
            UIKitDraw.gradient(CGRect(origin: .zero, size: canvas),
                               UIColor(red: 0.13, green: 0.15, blue: 0.21, alpha: 1),
                               UIColor(red: 0.01, green: 0.01, blue: 0.03, alpha: 1))
            let clock = DateFormatter()
            clock.dateFormat = "h:mm"
            UIKitDraw.text(clock.string(from: Date()), in: CGRect(x: 40, y: 16, width: 110, height: 30), size: 20, bold: true)

            func icon(_ s: Site, _ r: CGRect, label: Bool) {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: 5), blur: 9, color: UIColor(white: 0, alpha: 0.5).cgColor)
                UIColor.black.setFill()
                ctx.fillEllipse(in: r)
                ctx.restoreGState()
                if let img = s.image {
                    ctx.saveGState()
                    ctx.addEllipse(in: r)
                    ctx.clip()
                    img.draw(in: r)
                    ctx.restoreGState()
                } else {
                    s.color.setFill()
                    ctx.fillEllipse(in: r)
                    UIKitDraw.symbol(s.symbol, center: CGPoint(x: r.midX, y: r.midY), size: r.width * 0.42)
                }
                if label {
                    UIKitDraw.text(s.name, in: CGRect(x: r.midX - 52, y: r.maxY + 3, width: 104, height: 20), size: 13)
                }
                spots.append(Hotspot(rect: r.insetBy(dx: -6, dy: -6)) { [weak self] in self?.openApp(s) })
            }

            let colW = canvas.width / 4
            for (i, s) in slice.enumerated() {
                let r = CGRect(x: (CGFloat(i % 4) + 0.5) * colW - 39, y: 70 + CGFloat(i / 4) * 118, width: 78, height: 78)
                icon(s, r, label: true)
            }
            if pages > 1 {
                for i in 0..<pages {
                    let c = CGPoint(x: canvas.width / 2 + (CGFloat(i) - CGFloat(pages - 1) / 2) * 18, y: 656)
                    UIColor(white: 1, alpha: i == page ? 0.95 : 0.35).setFill()
                    ctx.fillEllipse(in: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
                }
                spots.append(Hotspot(rect: CGRect(x: canvas.width / 2 - 60, y: 640, width: 120, height: 32)) { [weak self] in
                    guard let self else { return }
                    self.homePage += 1
                    self.drawHome()
                })
            }
            UIKitDraw.glass(CGRect(x: 18, y: 676, width: canvas.width - 36, height: 80), 38)
            let dw = (canvas.width - 36) / CGFloat(max(1, dock.count))
            for (i, s) in dock.enumerated() {
                icon(s, CGRect(x: 18 + (CGFloat(i) + 0.5) * dw - 28, y: 688, width: 56, height: 56), label: false)
            }
        }
        screen.hotspots = spots
    }

    private func goHome() {
        guard phone else { return }
        drawHome()
    }

    private func openApp(_ s: Site) {
        guard let c = controller else { return }
        guard let raw = s.url, let url = URL(string: raw) else {
            if !s.phone { c.add(GalleryWindow(controller: c)) }
            return
        }
        desktop = s.desktop
        web.customUserAgent = desktop ? BrowserWindow.desktopUA : nil
        homeVisible = false
        screen.hotspots = []
        pageImage = nil
        videoImage = nil
        videoRect = .zero
        screen.contents = UIColor.black
        web.load(URLRequest(url: url))
    }

    // لا شيء يفتح تطبيقات الهاتف: كل الروابط تبقى هنا
    @MainActor
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.preferredContentMode = desktop ? .desktop : .mobile
        guard let url = action.request.url, let scheme = url.scheme?.lowercased(),
              ["http", "https", "about", "blob", "data"].contains(scheme) else { return (.cancel, preferences) }
        if let host = url.host, host == "apps.apple.com" || host == "itunes.apple.com" { return (.cancel, preferences) }
        // allow + 2 = السماح مع منع Universal Links من فتح التطبيق الأصلي
        let policy = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
        return (policy, preferences)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        SessionStore.shared.saveSoon()
    }

    private func js(_ s: String) { web.evaluateJavaScript(s, completionHandler: nil) }

    private func quoted(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [s]),
              let j = String(data: d, encoding: .utf8) else { return "''" }
        return "(\(j))[0]"
    }

    private func tap(_ p: CGPoint) {
        let script = "(window.__azy ? window.__azy.tap(\(p.x),\(p.y),\(desktop)) : (function(){var e=document.elementFromPoint(\(p.x),\(p.y));if(e){e.click();}return 0;})())"
        web.evaluateJavaScript(script) { [weak self] result, _ in
            if let self, (result as? NSNumber)?.intValue == 1 { self.controller?.showKeyboard(for: self) }
        }
    }

    private func pinch(_ factor: CGFloat, at p: CGPoint) {
        if theater || (phone && homeVisible) { return }
        js("window.__azy&&window.__azy.zoom(\(p.x),\(p.y),\(factor))")
    }

    private func scroll(_ dx: CGFloat, _ dy: CGFloat, at p: CGPoint) {
        if phone && homeVisible {
            // سحب أفقي على الشاشة الرئيسية = صفحة تطبيقات أخرى
            homeAcc += dx
            if abs(homeAcc) > 90 {
                homePage += homeAcc > 0 ? 1 : -1
                homeAcc = 0
                drawHome()
            }
            return
        }
        js("window.__azy&&window.__azy.scrollAt(\(p.x),\(p.y),\(dx),\(dy))")
    }

    func type(_ s: String) { js("document.execCommand('insertText',false,\(quoted(s)))") }
    func backspace() { js("document.execCommand('delete')") }
    func enter() { js("window.__azy&&window.__azy.enter()") }

    // النوافذ المنبثقة (مثل تسجيل الدخول بجوجل/فيسبوك/آبل) تُفتح كنافذة حقيقية مرتبطة بالصفحة
    // حتى ترجع نتيجة الدخول للموقع، والروابط العادية تُفتح في نفس النافذة
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated {
            webView.load(navigationAction.request)
            return nil
        }
        guard let c = controller else { return nil }
        let popup = BrowserWindow(url: nil, site: nil, configuration: configuration, desktop: desktop,
                                  host: c.browserHost, controller: c)
        c.add(popup)
        return popup.web
    }

    func webViewDidClose(_ webView: WKWebView) {
        close()
    }

    // السماح للمواقع باستخدام الكاميرا والميكروفون (مكالمات واتساب/تيليجرام)
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        // لا تمنح أي موقع صلاحية الكاميرا/الميكروفون بصمت؛ دع iOS يعرض طلب الإذن.
        decisionHandler(.prompt)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    @objc private func closeLiveOverlay() { close() }

    override func close() {
        liveCloseButton?.removeFromSuperview()
        liveCloseButton = nil
        stopDirect()
        web.stopLoading()
        web.removeFromSuperview()
        SessionStore.shared.save()
        super.close()
    }
}
