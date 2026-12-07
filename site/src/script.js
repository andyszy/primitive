<script>
(() => {
'use strict';

/* ---------------- data (all fictional) ---------------- */
const PROFILE = {
  work: {label:'sam@acme.dev', color:'#2e9d5b'},
  home: {label:'sam@lantern.family', color:'#e0761b'},
};
const ICON = {
  gmail:{bg:'#d6493a', t:'M'}, github:{bg:'#2b2f36', t:'GH'}, docs:{bg:'#3b78e7', t:'D'}, sheets:{bg:'#23a566', t:'S'},
  hn:{bg:'#e8772e', t:'HN'}, figmaTab:{bg:'#7a5af5', t:'F'},
  claude:{bg:'#c46a45', t:'C'}, chatgpt:{bg:'#3f8f7f', t:'◎'}, copilot:{bg:'#6a5bd6', t:'Co'},
  terminal:{bg:'#2a2a2f', t:'>_', mono:1}, figma:{bg:'#7a5af5', t:'F'}, notes:{bg:'#e2b93b', t:'N'}, finder:{bg:'#3e8ee6', t:'☺'},
  preview:{bg:'#5b8def', t:'P'}, calendar:{bg:'#e0524a', t:'31'}, music:{bg:'#e84a64', t:'♪'}, settings:{bg:'#7d8590', t:'⚙'},
  history:{bg:'#8a94a6', t:'↺'}, ask:{bg:'#c46a45', t:'C'}, google:{bg:'#6f7c8f', t:'G'},
};
function freshData(){
  let n = 0;
  const T = (title, host, icon, prof, m, path) => ({id:'t'+(n++), kind:'tab', title, sub:host, icon, prof, m, detail:'https://'+host+(path||'')});
  const S = (src, title, sub, icon, m, status, detail, code) => ({id:'s'+(n++), kind:'session', src, title, sub, icon, m, status, detail, code});
  const W = (title, app, icon, m) => ({id:'w'+(n++), kind:'window', title, sub:app, app, icon, m});
  const A = (title, icon) => ({id:'a'+(n++), kind:'app', title, sub:'Application', icon, m:null});
  const H = (title, host) => ({id:'h'+(n++), kind:'history', title, sub:host, icon:'history', m:null});
  return [
    T('Inbox – Gmail','mail.google.com','gmail','work',3,'/mail/u/0/#inbox'),
    T('Fix flaky checkout test · Pull Request #812','github.com','github','work',18,'/acme/storefront/pull/812'),
    T('Hacker News','news.ycombinator.com','hn','home',26),
    T('Q3 roadmap – Google Docs','docs.google.com','docs','work',75,'/document/d/1x7q/edit'),
    T('Inbox – Gmail','mail.google.com','gmail','home',130,'/mail/u/1/#inbox'),
    T('Checkout redesign – Figma','figma.com','figmaTab','work',300,'/design/k2Lw/checkout'),
    T('Untitled spreadsheet – Google Sheets','docs.google.com','sheets','work',8640,'/spreadsheets/d/9aQr/edit'),
    T('Untitled document – Google Docs','docs.google.com','docs','home',12960,'/document/d/3mZa/edit'),
    S('claude','Fix flaky checkout test','~/code/storefront','claude',0.5,'running','Claude: Found it. The test reads the clock before the cart loads, so I’m pinning the time.',true),
    S('chatgpt','Fix flaky timezone tests','~/code/billing','chatgpt',12,'idle','Codex: Switched the fixtures to UTC. Three runs in a row, all green.'),
    S('copilot','Fix flaky login spec','acme/web-app','copilot',62,'idle','Copilot: Added a wait for the redirect before the assertion.'),
    S('claude','Launch post, second draft','Chat','claude',140,'waiting','Claude: Want the HN version shorter than the Product Hunt one?'),
    S('chatgpt','Pasta for eight, two of them vegan','ChatGPT','chatgpt',1500,'idle','ChatGPT: Go with a big tray of baked ziti and keep the cheese on the side.'),
    W('storefront — zsh — 120×40','Terminal','terminal',0),
    W('billing — codex — 96×30','Terminal','terminal',12.5),
    W('Checkout redesign','Figma','figma',9),
    W('Launch checklist','Notes','notes',41),
    W('Downloads','Finder','finder',190),
    W('receipt-0412.pdf','Preview','preview',1460),
    A('Calendar','calendar'), A('Music','music'), A('System Settings','settings'), A('Figma','figma'), A('Notes','notes'),
    H('Tide tables · Half Moon Bay','tides.example.com'),
    H('Swift concurrency, explained','swiftbyexample.dev'),
  ];
}

/* ---------------- helpers ---------------- */
const $ = id => document.getElementById(id);
const esc = s => String(s).replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const ago = m => m==null ? '' : m<1 ? 'now' : m<60 ? Math.round(m)+'m ago' : m<1440 ? Math.round(m/60)+'h ago' : m<2880 ? 'yesterday' : Math.round(m/1440)+'d ago';
const isWS = (t,k) => k===0 || /[\s\-–—_/.·#:(|,]/.test(t[k-1]);
const range = (a,b) => { const r=[]; for(let i=a;i<b;i++) r.push(i); return r; };
const KIND = {tab:'Tab', window:'Window', app:'App', history:'History', ask:'Ask', google:'Web'};
const kindLabel = it => it.kind==='session' ? ({claude:'Claude', chatgpt:'ChatGPT', copilot:'Copilot'})[it.src] : KIND[it.kind];
const SCOPES = [
  {key:'all', title:'All', has:()=>true},
  {key:'tabs', title:'Tabs', has:it=>it.kind==='tab'},
  {key:'sessions', title:'Sessions', has:it=>it.kind==='session'},
  {key:'windows', title:'Windows', has:it=>it.kind==='window'},
  {key:'apps', title:'Apps', has:it=>it.kind==='app'},
  {key:'web', title:'Web', has:it=>it.kind==='history'},
  {key:'thisApp', title:'This App', has:it=>it.kind==='window' && it.app===state.frontApp},
];

// Match tiers, in the spirit of the app: 6 title starts with it, 5 a word starts with it,
// 4 initials, 3 a word in the subtitle starts with it, 2 anywhere in the title.
function tokMatch(tok, title, sub){
  if(title.startsWith(tok)) return {tier:6, idx:range(0,tok.length)};
  for(let k=1;k<title.length;k++) if(isWS(title,k) && title.startsWith(tok,k)) return {tier:5, idx:range(k,k+tok.length)};
  if(tok.length>=2){
    const ii=[]; let qi=0;
    for(let k=0;k<title.length && qi<tok.length;k++) if(isWS(title,k) && title[k]===tok[qi]){ ii.push(k); qi++; }
    if(qi===tok.length) return {tier:4, idx:ii};
  }
  if(sub.split(/[^a-z0-9]+/).some(w => w && w.startsWith(tok))) return {tier:3, idx:[]};
  const i = title.indexOf(tok);
  if(i>=0) return {tier:2, idx:range(i,i+tok.length)};
  return null;
}
function match(it, q){
  const title = it.title.toLowerCase(), ql = q.toLowerCase();
  if(title.startsWith(ql)) return {tier:6, hl:new Set(range(0,ql.length))};
  const sub = (it.sub||'').toLowerCase();
  let tier = 7; const hl = new Set();
  for(const tok of ql.split(/\s+/).filter(Boolean)){
    const r = tokMatch(tok, title, sub);
    if(!r) return null;
    tier = Math.min(tier, r.tier); r.idx.forEach(i=>hl.add(i));
  }
  if(ql.replace(/\s/g,'').length===1 && tier<5) return null;   // one letter: word starts only
  return {tier, hl};
}

/* ---------------- state + rendering ---------------- */
const state = {items:[], q:'', scope:'all', sel:0, rows:[], counts:{}, open:false, frontApp:'Terminal', frontId:null, typing:false};
const panel=$('panel'), qEl=$('q'), chipsEl=$('chips'), listEl=$('list'), footEl=$('foot');

function compute(){
  const q = state.q.trim();
  const sc = SCOPES.find(s=>s.key===state.scope);
  const counts = {};
  let rows;
  if(!q){
    SCOPES.forEach(s => counts[s.key] = state.items.filter(s.has).length);
    if(state.scope==='all'){
      rows = state.items.filter(it => it.m!=null && it.id!==state.frontId).sort((a,b)=>a.m-b.m).map(it=>({it}));
    } else {
      rows = state.items.filter(sc.has).sort((a,b)=>(a.m??1e9)-(b.m??1e9) || a.title.localeCompare(b.title)).map(it=>({it}));
    }
  } else {
    let hits = [];
    for(const it of state.items){ const r = match(it, q); if(r) hits.push({it, tier:r.tier, hl:r.hl}); }
    // Once anything matches at a word start, letters buried mid-word drop out.
    if(q.replace(/\s/g,'').length>=2 && hits.some(h=>h.tier>=4)) hits = hits.filter(h=>h.tier>=3);
    hits.sort((a,b)=> (b.tier-a.tier) || ((a.it.m??1e9)-(b.it.m??1e9)));
    SCOPES.forEach(s => counts[s.key] = hits.filter(h=>s.has(h.it)).length);
    rows = hits.filter(h=>sc.has(h.it));
    rows.push({it:{id:'ask', kind:'ask', title:'Ask Claude: '+q, sub:'new chat', icon:'ask'}});
    rows.push({it:{id:'google', kind:'google', title:'Search Google for “'+q+'”', sub:'google.com', icon:'google'}});
  }
  state.rows = rows; state.counts = counts;
  state.sel = Math.max(0, Math.min(state.sel, rows.length-1));
}

function iconHTML(it){
  const d = ICON[it.icon] || ICON.history;
  const st = it.status && it.status!=='idle'
    ? `<i class="st ${it.status}" style="animation-delay:-${Math.round(performance.now()%1800)}ms"></i>` : '';
  const badge = it.code ? '<i class="badge">&gt;</i>' : '';
  return `<span class="ic${d.mono?' mono':''}" style="background:${d.bg}">${esc(d.t)}${badge}${st}</span>`;
}
function hlTitle(title, hl){
  if(!hl || !hl.size) return esc(title);
  let out='', on=false;
  for(let i=0;i<title.length;i++){
    const h = hl.has(i);
    if(h && !on){ out+='<em>'; on=true; }
    if(!h && on){ out+='</em>'; on=false; }
    out += esc(title[i]);
  }
  return out + (on?'</em>':'');
}
function subHTML(it){
  let s = esc(it.sub||'');
  if(it.status==='running') s += ' · running';
  if(it.status==='waiting') s += ' · <span class="wait">waiting for you</span>';
  return s;
}
const verb = it => it.kind==='session' ? 'Resume' : it.kind==='app' ? 'Open' : it.kind==='ask' ? 'Ask' : it.kind==='google' ? 'Search' : it.kind==='history' ? 'Open' : 'Switch';
const closeVerb = it => it.kind==='tab'||it.kind==='window' ? 'Close' : it.kind==='app' ? 'Quit' : null;

function render(){
  compute();
  // field
  qEl.innerHTML = state.q
    ? `<span>${esc(state.q).replace(/ /g,'&nbsp;')}</span><span class="caret"></span>`
    : `<span class="caret"></span><span class="ph">${state.scope==='all' ? 'Search tabs, Claude, windows, apps, or type a URL' : 'Search '+esc(SCOPES.find(s=>s.key===state.scope).title.toLowerCase())+'…'}</span>`;
  panel.classList.toggle('typing', state.typing);
  // chips
  const showThisApp = state.frontApp && state.frontApp!=='Google Chrome';
  const waiting = state.items.filter(i=>i.status==='waiting').length;
  chipsEl.innerHTML = SCOPES.filter(s=>s.key!=='thisApp' || showThisApp).map(s=>{
    const n = state.counts[s.key];
    const wb = s.key==='sessions' && waiting ? `<span class="wb">${waiting}</span>` : '';
    const title = s.key==='thisApp' ? state.frontApp : s.title;
    const cls = ['cc', state.scope===s.key?'on':'', s.key!=='all' && n===0 ? 'zero':'', wb?'has-wb':''].join(' ');
    return `<span class="${cls}">${esc(title)}${s.key!=='all' ? ` <span class="n">${n}</span>` : ''}${wb}</span>`;
  }).join('');
  // list
  let h = '';
  if(!state.q.trim()) h += `<div class="sect">${state.scope==='all' ? 'Recent' : esc(SCOPES.find(s=>s.key===state.scope).title)}</div>`;
  state.rows.forEach((r,i)=>{
    const it = r.it, sel = i===state.sel;
    const detail = sel && (it.kind==='tab' || it.kind==='session') && it.detail;
    const prof = it.prof ? PROFILE[it.prof] : null;
    h += `<div class="row${sel?' sel':''}${detail?' tall':''}" data-id="${it.id}">
      ${iconHTML(it)}
      <span class="kind">${kindLabel(it)}</span>
      <div class="main"><div class="l1"><span class="t">${hlTitle(it.title, r.hl)}</span><span class="s">${subHTML(it)}</span></div>${detail?`<div class="l2">${esc(it.detail)}</div>`:''}</div>
      ${prof ? `<span class="pill" style="background:${prof.color}">${esc(prof.label)}</span>` : ''}
      <span class="when">${it.kind==='app'||it.kind==='history'||it.kind==='ask'||it.kind==='google' ? '' : ago(it.m)}</span>
    </div>`;
  });
  listEl.innerHTML = h;
  // footer
  const cur = state.rows[state.sel] && state.rows[state.sel].it;
  const n = state.rows.filter(r=>r.it.kind!=='ask' && r.it.kind!=='google').length;
  const scTitle = state.scope==='thisApp' ? state.frontApp : SCOPES.find(s=>s.key===state.scope).title;
  const left = state.q.trim() ? `${n} result${n===1?'':'s'}${state.scope==='all'?'':' in '+scTitle}` : 'Aleph';
  const cv = cur && closeVerb(cur);
  footEl.innerHTML = `<span class="left">${esc(left)}</span>
    <span class="k opt"><kbd data-k="↑">↑</kbd><kbd data-k="↓">↓</kbd> Move</span>
    <span class="k"><kbd data-k="↵">↵</kbd> ${cur ? verb(cur) : 'Open'}</span>
    ${cur && (cur.kind==='tab'||cur.kind==='window') ? '<span class="k opt"><kbd data-k="⇥">⇥</kbd> Instruct</span>' : ''}
    ${cv ? `<span class="k opt"><kbd data-k="⌘⌫">⌘⌫</kbd> ${cv}</span>` : ''}
    <span class="k"><kbd data-k="esc">esc</kbd></span>`;
}

/* ---------------- desktop ---------------- */
function bringFront(win){
  $('winChrome').classList.toggle('front', win==='chrome');
  $('winTerm').classList.toggle('front', win==='term');
  state.frontApp = win==='chrome' ? 'Google Chrome' : 'Terminal';
  $('mbApp').textContent = state.frontApp;
}
function arrive(it){
  it.m = 0;
  state.items.forEach(o => { if(o!==it && o.m!=null && o.m<1) o.m = 1; });
  if(it.kind==='tab'){
    $('chromeTab').textContent = it.title;
    $('chromeUrl').textContent = it.detail.replace('https://','');
    $('chromeAv').style.background = PROFILE[it.prof].color;
    state.frontId = it.id;
    bringFront('chrome');
  } else if(it.kind==='session'){
    $('termTitle').textContent = 'storefront — claude — 120×40';
    $('termBody').innerHTML = '<span class="g">~/code/storefront</span> <span class="d">claude</span>\n<span class="o">●</span> Found it. The test reads the clock before the cart\n  loads, so I’m pinning the time.\n<span class="d">  Running npm test -- checkout…</span>';
    const w = state.items.find(o=>o.kind==='window' && o.title.startsWith('storefront'));
    if(w){ w.title = 'storefront — claude — 120×40'; w.m = 0; state.frontId = w.id; }
    bringFront('term');
  }
}
function resetDesktop(){
  $('chromeTab').textContent = 'Fix flaky checkout test · Pull Request #812';
  $('chromeUrl').textContent = 'github.com/acme/storefront/pull/812';
  $('chromeAv').style.background = PROFILE.work.color;
  $('termTitle').textContent = 'storefront — zsh — 120×40';
  $('termBody').innerHTML = '<span class="g">~/code/storefront</span> <span class="d">main</span>\n$ npm test -- checkout\n<span class="o">  ✕ applies coupon after cart loads (flaky)</span>\n  ✓ 46 passed, 1 failed\n$ <span class="d">▍</span>';
  bringFront('term');
}

/* ---------------- caption ---------------- */
const capKeys=$('capKeys'), capSay=$('capSay');
let typedCap = null;
function caption(text){ capKeys.innerHTML=''; typedCap=null; capSay.innerHTML = text; }
function addCap(label, cls){
  const k = document.createElement('span');
  k.className = 'cap hit' + (cls ? ' '+cls : '');
  k.textContent = label;
  capKeys.appendChild(k);
  setTimeout(()=>k.classList.remove('hit'), 220);
  return k;
}
function flashFoot(key){
  const k = footEl.querySelector(`kbd[data-k="${key}"]`);
  if(k){ k.classList.add('hit'); setTimeout(()=>k.classList.remove('hit'), 220); }
}
function press(label){ typedCap = null; addCap(label); flashFoot(label); }

/* ---------------- timing (pausable) ---------------- */
let paused = false, offscreen = false;
function sleep(ms){
  return new Promise(res => {
    let left = ms, last = performance.now();
    (function tick(){
      const now = performance.now();
      if(!paused && !offscreen && !document.hidden) left -= now - last;
      last = now;
      if(left <= 0) res(); else setTimeout(tick, Math.min(30, Math.max(4, left)));
    })();
  });
}
// Uneven, human key timing: a base rhythm with jitter, a beat longer at spaces.
async function type(text){
  state.typing = true;
  for(const ch of text){
    await sleep(ch===' ' ? 150 + Math.random()*90 : 70 + Math.random()*95);
    state.q += ch;
    if(!typedCap){ typedCap = addCap('', 'txt'); }
    typedCap.textContent = state.q;
    render();
  }
  state.typing = false; render();
}

/* ---------------- the script ---------------- */
async function openPanel(){
  state.q=''; state.scope='all'; state.sel=0; state.typing=false;
  render();
  panel.classList.remove('off');
}
function closePanel(){ panel.classList.add('off'); }
async function choose(){
  const el = listEl.querySelector('.row.sel');
  if(el){ el.classList.remove('flash'); void el.offsetWidth; el.classList.add('flash'); }
  await sleep(140);
  const it = state.rows[state.sel].it;
  closePanel();
  await sleep(90);
  arrive(it);
}
async function closeRow(){
  const it = state.rows[state.sel] && state.rows[state.sel].it;
  const el = listEl.querySelector('.row.sel');
  if(!it || !el || !closeVerb(it)) return;
  el.classList.add('closing');
  await sleep(170);
  el.classList.add('collapse');
  await sleep(110);
  state.items = state.items.filter(o=>o!==it);
  render();
}

async function beatGmail(){
  caption('Two Gmail inboxes, one per Chrome profile. The <b>colored pill</b> says which is which.');
  await sleep(700);
  press('⌘Space'); await openPanel(); await sleep(520);
  await type('gm'); await sleep(900);
  press('↓'); state.sel = 1; render(); await sleep(1000);
  press('↵'); await choose(); await sleep(1500);
}
async function beatSessions(){
  caption('Claude Code, Codex and Copilot, all in one list. The <b>pulsing dot</b> means Claude is still working.');
  await sleep(500);
  press('⌘Space'); await openPanel(); await sleep(420);
  await type('fix flaky'); await sleep(2300);
  press('↵'); await choose(); await sleep(1500);
}
async function beatScopes(){
  caption('A number key changes scope. <b>⌘4</b> is Windows, <b>⌘2</b> is Tabs.');
  await sleep(500);
  press('⌘Space'); await openPanel(); await sleep(1100);
  press('⌘4'); state.scope='windows'; state.sel=0; render(); await sleep(1500);
  press('⌘2'); state.scope='tabs'; state.sel=0; render(); await sleep(1300);
}
async function beatClose(){
  caption('<b>⌘⌫</b> closes the highlighted tab, and the panel stays open for the next one.');
  typedCap = null;
  await type('untitled'); await sleep(900);
  press('⌘⌫'); await closeRow(); await sleep(650);
  press('⌘⌫'); await closeRow(); await sleep(1300);
}
async function beatEsc(){
  caption('<b>esc</b> dismisses it in one press.');
  await sleep(500);
  press('esc'); closePanel(); await sleep(1900);
}

function reset(){
  state.items = freshData();
  state.frontId = state.items.find(i=>i.kind==='window' && i.title.startsWith('storefront')).id;
  state.q=''; state.scope='all'; state.sel=0;
  resetDesktop();
}

async function loop(){
  for(;;){
    reset();
    await beatGmail();
    await beatSessions();
    await beatScopes();
    await beatClose();
    await beatEsc();
  }
}

/* ---------------- controls ---------------- */
const pp=$('pp');
function setPaused(p){
  paused = p;
  pp.setAttribute('aria-label', p ? 'Play demo' : 'Pause demo');
  $('ppText').textContent = p ? 'Play' : 'Pause';
  $('ppIcon').innerHTML = p
    ? '<path d="M3 1.8v8.4c0 .5.5.8.9.5l6.6-4.2c.4-.2.4-.8 0-1L3.9 1.3c-.4-.3-.9 0-.9.5z" fill="currentColor"/>'
    : '<rect x="2" y="1.5" width="2.6" height="9" rx="0.8" fill="currentColor"/><rect x="7.4" y="1.5" width="2.6" height="9" rx="0.8" fill="currentColor"/>';
  document.querySelectorAll('.st.running').forEach(e=>e.style.animationPlayState = p ? 'paused' : '');
}
pp.addEventListener('click', ()=>setPaused(!paused));
if('IntersectionObserver' in window){
  new IntersectionObserver(es => { offscreen = !es[0].isIntersecting; }).observe($('stage'));
}

/* ---------------- start ---------------- */
const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
if(reduced){
  // A still frame of the best moment, with every beat written out underneath.
  $('stage').classList.add('reduced');
  reset();
  state.q = 'fix flaky'; panel.classList.remove('off');
  render();
} else {
  loop();
}
})();
</script>
