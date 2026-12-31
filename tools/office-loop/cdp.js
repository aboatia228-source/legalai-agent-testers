#!/usr/bin/env node
/**
 * التحكم في الواجهة عبر بروتوكول التطوير بتاع الـWebView.
 *
 * اللمس الصناعي على محاكي بطيء بيتفسر غلط (ضغطة طويلة أو سحب). هنا بنوصل
 * للصفحة اللي جوّه الـAPK من بروتوكول التطوير: التنقل والضغط على الأزرار
 * الحقيقية. اللمس بيتبعت كإدخال من المحرك نفسه (Input.dispatchMouseEvent)
 * عشان الحدث يوصل للتطبيق trusted، مش event مركّب من الجافاسكريبت.
 *
 * ده مسار الكود مش إصبع — وبيتقول كده صريح في كل تقرير.
 *
 * الاستخدام:
 *   node cdp.js <port> eval "<js>"
 *   node cdp.js <port> texts
 *   node cdp.js <port> dom            (هيكل الشريط السفلي وخصائص الـaria)
 *   node cdp.js <port> click "<نص>"   (حدث مركّب — للتشخيص)
 *   node cdp.js <port> tap "<نص>"     (لمسة حقيقية على العنصر بالنص)
 *   node cdp.js <port> tab "<نص الشاشة>" ["<نص لازم يظهر بعدها>"]
 *   node cdp.js <port> more          (تشخيص فتح «المزيد»)
 *   node cdp.js <port> menu          (أسماء الشاشات في «المزيد»)
 *   node cdp.js <port> setfile "<مسار الملف على الجهاز>"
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

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** لمسة على نقطة: الأحداث بتيجي من محرك العرض نفسه، مش مركّبة. */
async function tapPoint(client, x, y) {
  await client.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, button: 'none' });
  await client.send('Input.dispatchMouseEvent', {
    type: 'mousePressed',
    x,
    y,
    button: 'left',
    buttons: 1,
    clickCount: 1,
  });
  await sleep(70);
  await client.send('Input.dispatchMouseEvent', {
    type: 'mouseReleased',
    x,
    y,
    button: 'left',
    buttons: 0,
    clickCount: 1,
  });
}

/**
 * بيدوّر على زرار/لينك بالنص أو بالـaria-label، ويرجّع مركزه.
 * النصوص المخفية بالـCSS مش بتتحسب: بنقارن innerText اللي بيتعرض فعلاً.
 */
function locateScript(needle, scopeSelector) {
  return `(function(){
    var needle = ${JSON.stringify(needle)};
    var scope = ${JSON.stringify(scopeSelector)} ? document.querySelector(${JSON.stringify(scopeSelector)}) : document;
    if (!scope) return JSON.stringify({ found: false, reason: 'no-scope' });
    function txt(el){
      return ((el.innerText || '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '')).trim();
    }
    function shown(el){
      var r = el.getBoundingClientRect();
      if (!(r.width > 0 && r.height > 0)) return false;
      var cs = getComputedStyle(el);
      return cs.visibility !== 'hidden' && cs.display !== 'none';
    }
    var nodes = Array.prototype.slice.call(scope.querySelectorAll('button, [role=tab], [role=button], a')).filter(shown);
    var hit = nodes.filter(function(n){ return txt(n).indexOf(needle) !== -1; })[0];
    if (!hit) {
      return JSON.stringify({ found: false, count: nodes.length, texts: nodes.map(function(n){ return txt(n).slice(0, 18); }).slice(0, 40) });
    }
    hit.scrollIntoView({ block: 'center' });
    var r = hit.getBoundingClientRect();
    return JSON.stringify({ found: true, index: nodes.indexOf(hit), x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), label: txt(hit).slice(0, 30) });
  })()`;
}

/**
 * ضغطة بكود الصفحة نفسها: el.click() بينادي نفس onClick اللي الإصبع بينادي
 * عليه. مفيش هنا أي event مركّب بالجافاسكريبت.
 */
function clickIndexScript(needle, scopeSelector) {
  return `(function(){
    var needle = ${JSON.stringify(needle)};
    var scope = ${JSON.stringify(scopeSelector)} ? document.querySelector(${JSON.stringify(scopeSelector)}) : document;
    if (!scope) return 'no-scope';
    function txt(el){
      return ((el.innerText || '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '')).trim();
    }
    function shown(el){
      var r = el.getBoundingClientRect();
      if (!(r.width > 0 && r.height > 0)) return false;
      var cs = getComputedStyle(el);
      return cs.visibility !== 'hidden' && cs.display !== 'none';
    }
    var nodes = Array.prototype.slice.call(scope.querySelectorAll('button, [role=tab], [role=button], a')).filter(shown);
    var hit = nodes.filter(function(n){ return txt(n).indexOf(needle) !== -1; })[0];
    if (!hit) return 'not-found';
    hit.click();
    return 'clicked:' + txt(hit).slice(0, 30);
  })()`;
}

const CLICK_MORE_SCRIPT = `(function(){
  function shown(el){
    var r = el.getBoundingClientRect();
    if (!(r.width > 0 && r.height > 0)) return false;
    var cs = getComputedStyle(el);
    return cs.visibility !== 'hidden' && cs.display !== 'none';
  }
  var hit = document.querySelector('nav.app-bottombar button[aria-expanded]')
        || document.querySelector('nav button[aria-expanded]');
  if (!hit) {
    var nodes = Array.prototype.slice.call(document.querySelectorAll('button')).filter(shown);
    hit = nodes.filter(function(n){ return (n.innerText || '').indexOf('المزيد') !== -1; })[0];
  }
  if (!hit) return 'no-more-button';
  var before = hit.getAttribute('aria-expanded');
  hit.click();
  return 'clicked-more:before=' + before + ':class=' + String(hit.className).slice(0, 40);
})()`;

/** زرار «المزيد» في الشريط السفلي: بيتعرف عليه بـaria-expanded لأن عنوانه مخفي. */
const MORE_SCRIPT = `(function(){
  function shown(el){
    var r = el.getBoundingClientRect();
    if (!(r.width > 0 && r.height > 0)) return false;
    var cs = getComputedStyle(el);
    return cs.visibility !== 'hidden' && cs.display !== 'none';
  }
  // أول عنصر بـaria-expanded في الصفحة مش بالضرورة «المزيد» (فيه عناصر تانية
  // بتستخدم نفس الخاصية). الشريط السفلي هو المصدر: nav.app-bottombar.
  var hit = document.querySelector('nav.app-bottombar button[aria-expanded]')
        || document.querySelector('nav button[aria-expanded]');
  if (!hit) {
    var nodes = Array.prototype.slice.call(document.querySelectorAll('button')).filter(shown);
    hit = nodes.filter(function(n){ return (n.innerText || '').indexOf('المزيد') !== -1; })[0];
    if (!hit) return JSON.stringify({ found: false, count: nodes.length });
  }
  if (!shown(hit)) return JSON.stringify({ found: false, reason: 'hidden' });
  var r = hit.getBoundingClientRect();
  return JSON.stringify({ found: true, x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) });
})()`;

const DIALOG_SCRIPT = `(function(){
  var d = document.querySelector('[role=dialog]');
  return JSON.stringify({ open: Boolean(d), texts: d ? (d.innerText || '').replace(/\\n+/g, ' | ').slice(0, 400) : '' });
})()`;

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
    } else if (command === 'dom') {
      const script = `(function(){
        function box(el){ var r = el.getBoundingClientRect(); return Math.round(r.width) + 'x' + Math.round(r.height); }
        var navs = Array.prototype.slice.call(document.querySelectorAll('nav')).map(function(n){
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
        return JSON.stringify({ navs: navs, body: (document.body.innerText || '').replace(/\\n+/g, ' | ').slice(0, 500) });
      })()`;
      console.log(await evaluate(client, script));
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
    } else if (command === 'tap') {
      const loc = JSON.parse(await evaluate(client, locateScript(args[0] || '', null)));
      if (!loc.found) {
        console.log('not-found:' + JSON.stringify(loc).slice(0, 400));
      } else {
        await tapPoint(client, loc.x, loc.y);
        console.log(`tapped:${loc.label} at ${loc.x},${loc.y}`);
      }
    } else if (command === 'tab') {
      // التنقل الحقيقي في البرنامج: الشريط السفلي فيه سبعة أو تمانية أقسام بس،
      // والباقي جوّه «المزيد». الشاشات زي «المستخدمون والمزامنة» مش في الشريط
      // خالص، فالدوران على أزرار الـnav لوحده ما بيوصلهاش أبداً.
      // الضغط بـel.click() — نفس onClick اللي الإصبع بينادي عليه.
      const needle = args[0] || '';
      const verify = args[1] || '';
      let status = 'unknown';
      const direct = JSON.parse(await evaluate(client, locateScript(needle, null)));
      if (direct.found) {
        status = await evaluate(client, clickIndexScript(needle, null));
        await sleep(1300);
      } else {
        const moreLoc = JSON.parse(await evaluate(client, MORE_SCRIPT));
        if (!moreLoc.found) {
          status = 'no-more-button:' + JSON.stringify(moreLoc);
        } else {
          const moreClick = await evaluate(client, CLICK_MORE_SCRIPT);
          await sleep(1300);
          const dialog = JSON.parse(await evaluate(client, DIALOG_SCRIPT));
          if (!dialog.open) {
            status = 'more-did-not-open (' + moreClick + ')';
          } else {
            const itemClick = await evaluate(client, clickIndexScript(needle, '[role=dialog]'));
            if (itemClick === 'not-found') {
              status = 'not-in-more:' + (dialog.texts || '').slice(0, 400);
            } else {
              await sleep(1600);
              status = 'opened';
            }
          }
        }
      }
      if (verify && status === 'opened') {
        const seen = await evaluate(
          client,
          `(document.body.innerText || '').indexOf(${JSON.stringify(verify)}) !== -1`
        );
        status += seen ? ' +verified' : ' +missing:' + verify;
      }
      console.log(status);
    } else if (command === 'more') {
      // تشخيص فتح «المزيد»: aria-expanded قبل وبعد، والشيت في الـDOM ولا لأ.
      const before = await evaluate(client, `(function(){var b=document.querySelector('nav.app-bottombar button[aria-expanded]');return b?b.getAttribute('aria-expanded'):'none';})()`);
      const clicked = await evaluate(client, CLICK_MORE_SCRIPT);
      await sleep(1200);
      const after = await evaluate(client, `JSON.stringify({
        aria: (function(){var b=document.querySelector('nav.app-bottombar button[aria-expanded]');return b?b.getAttribute('aria-expanded'):'none';})(),
        groups: document.querySelectorAll('.more-groups').length,
        dialogs: document.querySelectorAll('[role=dialog]').length,
        items: document.querySelectorAll('.more-groups__item').length,
        body: (document.body.innerText||'').replace(/\\n+/g,' | ').slice(0,300)
      })`);
      console.log('before=' + before + ' ' + clicked + ' after=' + after);
    } else if (command === 'menu') {
      // قائمة «المزيد» كما هي على الجهاز ده: أسماء الشاشات اللي جوّاها.
      // بتتفتح لو مقفولة، تتطبع، وتتقفل تاني عشان اللي بعدها ما يتأثرش.
      const before = JSON.parse(await evaluate(client, DIALOG_SCRIPT));
      if (!before.open) {
        const click = await evaluate(client, CLICK_MORE_SCRIPT);
        if (click === 'no-more-button') {
          console.log('no-more-button');
          return;
        }
        await sleep(1200);
      }
      const items = await evaluate(
        client,
        `JSON.stringify(Array.prototype.slice.call(document.querySelectorAll('[role=dialog] .more-groups__item')).map(function(b){ return (b.innerText || '').trim(); }))`
      );
      console.log(items);
      await evaluate(client, CLICK_MORE_SCRIPT);
      await sleep(600);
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
