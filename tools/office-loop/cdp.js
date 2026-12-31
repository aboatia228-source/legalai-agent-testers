#!/usr/bin/env node
/**
 * التحكم في الواجهة عبر بروتوكول التطوير بتاع الـWebView.
 *
 * اللمس الصناعي على محاكي بطيء بيتفسر غلط (ضغطة طويلة أو سحب). هنا بننادي
 * نفس الزرار في الصفحة اللي جوّه الـAPK: click() على العنصر الحقيقي، فالكود
 * بتاع التطبيق هو اللي بينفّذ. ده مسار الكود مش إصبع — وبيتقول كده صريح.
 *
 * الاستخدام:
 *   node cdp.js <port> eval "<js>"
 *   node cdp.js <port> click "<نص الزرار>"
 *   node cdp.js <port> tab "<نص الشاشة>" ["<نص لازم يظهر بعدها>"]
 *   node cdp.js <port> setfile "<مسار الملف على الجهاز>" ["<اسم الحقل>"]
 *   node cdp.js <port> dom   (هيكل الشريط السفلي وخصائص الـaria)
 *   node cdp.js <port> texts
 */
const WebSocket = require('ws');

const [port, command, ...args] = process.argv.slice(2);

async function pageTarget() {
  const response = await fetch(`http://127.0.0.1:${port}/json`);
  const targets = await response.json();
  const page = targets.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
  if (!page) throw new Error('no page target: ' + JSON.stringify(targets).slice(0, 300));
  return page;
}

function connect(url) {
  return new Promise((resolve, reject) => {
    const socket = new WebSocket(url);
    let nextId = 1;
    const pending = new Map();
    socket.on('open', () =>
      resolve({
        send(method, params) {
          const id = nextId++;
          socket.send(JSON.stringify({ id, method, params }));
          return new Promise((res, rej) => pending.set(id, { res, rej }));
        },
        close: () => socket.close(),
      })
    );
    socket.on('message', (raw) => {
      const message = JSON.parse(raw.toString());
      if (message.id && pending.has(message.id)) {
        const { res, rej } = pending.get(message.id);
        pending.delete(message.id);
        if (message.error) rej(new Error(JSON.stringify(message.error)));
        else res(message.result);
      }
    });
    socket.on('error', reject);
  });
}

async function evaluate(client, expression) {
  const result = await client.send('Runtime.evaluate', {
    expression,
    awaitPromise: true,
    returnByValue: true,
  });
  if (result.exceptionDetails) {
    throw new Error(JSON.stringify(result.exceptionDetails).slice(0, 400));
  }
  return result.result.value;
}

(async () => {
  const target = await pageTarget();
  const client = await connect(target.webSocketDebuggerUrl);
  try {
    if (command === 'eval') {
      console.log(JSON.stringify(await evaluate(client, args[0])));
    } else if (command === 'texts') {
      const text = await evaluate(
        client,
        `document.body.innerText.replace(/\\n+/g, ' | ').slice(0, 3000)`
      );
      console.log(text);
    } else if (command === 'click') {
      const needle = JSON.stringify(args[0]);
      const script = `(function(){
        var needle = ${needle};
        var nodes = Array.prototype.slice.call(document.querySelectorAll('button, a, [role=button], [role=tab]'));
        var hit = nodes.filter(function(n){ return (n.innerText || n.textContent || '').indexOf(needle) !== -1; })[0];
        if (!hit) { return 'not-found'; }
        hit.scrollIntoView({block: 'center'});
        ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(t){
          var Ctor = t.indexOf('pointer') === 0 ? PointerEvent : MouseEvent;
          hit.dispatchEvent(new Ctor(t, {bubbles: true, cancelable: true, view: window}));
        });
        return 'clicked:' + (hit.innerText || '').trim().slice(0, 40);
      })()`;
      console.log(await evaluate(client, script));
    } else if (command === 'nav') {
      // أزرار الشريط السفلي أيقونات من غير نص، فبنلف عليها ونقف عند أول واحدة
      // بتفتح الشاشة اللي بنستناها.
      const needle = JSON.stringify(args[0]);
      const script = `(async function(){
        var needle = ${needle};
        var navs = Array.prototype.slice.call(document.querySelectorAll('nav button, nav a, [role=tablist] button'));
        function visible(el) {
          if (!el) return false;
          var r = el.getBoundingClientRect();
          return r.width > 0 && r.height > 0 && el.offsetParent !== null;
        }
        function fire(el) {
          ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(t){
            var Ctor = t.indexOf('pointer') === 0 ? PointerEvent : MouseEvent;
            el.dispatchEvent(new Ctor(t, {bubbles: true, cancelable: true, view: window}));
          });
        }
        for (var i = 0; i < navs.length; i++) {
          fire(navs[i]);
          await new Promise(function(r){ setTimeout(r, 700); });
          // النص ممكن يكون موجود في القائمة المخفية، فبنشترط إنه يكون ظاهر فعلاً
          var hits = Array.prototype.slice.call(document.querySelectorAll('*')).filter(function(el){
            return el.children.length === 0 && (el.textContent || '').indexOf(needle) !== -1 && visible(el);
          });
          if (hits.length) return 'opened at ' + i + ' of ' + navs.length;
        }
        return 'not-found in ' + navs.length + ' nav items';
      })()`;
      console.log(await evaluate(client, script));
    } else if (command === 'tab') {
      // التنقل الحقيقي في البرنامج: الشريط السفلي فيه سبعة أو تمانية أقسام
      // بس، والباقي جوّه «المزيد». الشاشات زي «المستخدمون والمزامنة» مش في
      // الشريط خالص، فالدوران على أزرار الـnav لوحده ما بيوصلهاش أبداً.
      //
      // عناوين الشريط بتتخفي بالـCSS على الشاشات الضيقة (innerText بيرجع فاضي)،
      // فزرار «المزيد» بيتعرف عليه بـaria-expanded مش بنصه.
      const needle = JSON.stringify(args[0]);
      const verify = JSON.stringify(args[1] || '');
      const script = `(async function(){
        var needle = ${needle};
        var verify = ${verify};
        function sleep(ms){ return new Promise(function(r){ setTimeout(r, ms); }); }
        function fire(el){
          ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(t){
            var Ctor = t.indexOf('pointer') === 0 ? PointerEvent : MouseEvent;
            el.dispatchEvent(new Ctor(t, {bubbles: true, cancelable: true, view: window}));
          });
        }
        function shown(el){
          var r = el.getBoundingClientRect();
          if (!(r.width > 0 && r.height > 0)) return false;
          var cs = window.getComputedStyle(el);
          return cs.visibility !== 'hidden' && cs.display !== 'none';
        }
        function txt(el){
          return ((el.innerText || '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '')).trim();
        }
        function buttons(scope){
          return Array.prototype.slice.call((scope || document).querySelectorAll('button, [role=tab], [role=button], a')).filter(shown);
        }
        var hit = buttons().filter(function(n){
          return !n.closest('[role=dialog]') && txt(n).indexOf(needle) !== -1;
        })[0];
        if (hit) {
          fire(hit);
          await sleep(900);
        } else {
          var dialog = document.querySelector('[role=dialog]');
          if (!dialog) {
            var more = buttons().filter(function(n){ return n.hasAttribute('aria-expanded'); })[0]
                    || buttons().filter(function(n){ return txt(n).indexOf('المزيد') !== -1; })[0];
            if (!more) return 'no-more-button:' + buttons().length;
            fire(more);
            await sleep(1000);
            dialog = document.querySelector('[role=dialog]');
          }
          if (!dialog) return 'more-did-not-open';
          hit = buttons(dialog).filter(function(n){ return txt(n).indexOf(needle) !== -1; })[0];
          if (!hit) return 'not-in-more:' + (dialog.innerText || '').replace(/\\n+/g, ' | ').slice(0, 400);
          fire(hit);
          await sleep(1400);
        }
        var out = 'opened';
        if (verify) {
          out += (document.body.innerText || '').indexOf(verify) !== -1 ? ' +verified' : ' +missing:' + verify;
        }
        return out;
      })()`;
      console.log(await evaluate(client, script));
    } else if (command === 'dom') {
      // تشخيص هيكل التنقل من غير ما نبقى محتاجين تشغيل تاني: الشريط وأزراره
      // وخصائص الـaria بتاعتهم ونص الصفحة اللي ظاهر.
      const script = `(function(){
        function box(el){ var r = el.getBoundingClientRect(); return Math.round(r.width) + 'x' + Math.round(r.height); }
        var navs = Array.prototype.slice.call(document.querySelectorAll('nav, [class*=bottombar]')).map(function(n){
          return {
            cls: String(n.className).slice(0, 60),
            kids: Array.prototype.slice.call(n.querySelectorAll('button')).map(function(b){
              return {
                t: (b.innerText || '').trim().slice(0, 20),
                aria: [b.getAttribute('aria-expanded'), b.getAttribute('aria-label'), b.getAttribute('aria-current')].join('/'),
                box: box(b)
              };
            })
          };
        });
        return JSON.stringify({navs: navs, body: (document.body.innerText || '').replace(/\\n+/g, ' | ').slice(0, 500)});
      })()`;
      console.log(await evaluate(client, script));
    } else if (command === 'setfile') {
      const path = args[0];
      const doc = await client.send('DOM.getDocument', { depth: -1, pierce: true });
      const found = await client.send('DOM.querySelector', {
        nodeId: doc.root.nodeId,
        selector: 'input[type=file]',
      });
      if (!found.nodeId) {
        console.log('no-file-input');
      } else {
        await client.send('DOM.setFileInputFiles', { nodeId: found.nodeId, files: [path] });
        console.log('file-set:' + path);
      }
    } else {
      console.log('unknown command');
      process.exitCode = 2;
    }
  } finally {
    client.close();
  }
})().catch((error) => {
  console.error('cdp error: ' + error.message);
  process.exitCode = 1;
});
