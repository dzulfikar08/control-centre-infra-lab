// Headless screenshots for the lab docs. Uses the system Chromium with a throwaway
// profile; never opens a visible window.
//
//   node shot.mjs term <out.png> <title> <file.txt>      render real command output
//   node shot.mjs url  <out.png> <url> [opts-json]       screenshot a web page
//
// url opts: {"width":1400,"height":900,"waitFor":"css","delay":ms,"fullPage":true,"hideText":["Author:"],
//            "login":{"user":"admin","pass":"..."},"click":["css",...],"clip":"css"}
import puppeteer from "puppeteer-core";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const CHROME = process.env.CHROME || "/usr/lib/chromium/chromium";

const ANSI = {30: "#4b5263", 31: "#e06c75", 32: "#98c379", 33: "#e5c07b", 34: "#61afef", 35: "#c678dd",
  36: "#56b6c2", 37: "#dcdfe4", 90: "#7f848e", 91: "#ff7b86", 92: "#b5e890", 93: "#ffd68a", 94: "#8cc8ff",
  95: "#e0a3f0", 96: "#7fdbe6", 97: "#ffffff"};

function esc(s) {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

// minimal SGR -> HTML (colors + bold), plus a few highlight rules for readability
function ansiToHtml(text) {
  let out = "", open = false;
  const parts = text.split(/\x1b\[([0-9;]*)m/);
  for (let i = 0; i < parts.length; i++) {
    if (i % 2 === 0) { out += esc(parts[i]); continue; }
    if (open) { out += "</span>"; open = false; }
    const codes = parts[i].split(";").map(Number);
    let style = "";
    for (const c of codes) {
      if (ANSI[c]) style += `color:${ANSI[c]};`;
      if (c === 1) style += "font-weight:700;";
    }
    if (style) { out += `<span style="${style}">`; open = true; }
  }
  if (open) out += "</span>";
  return out
    .replace(/^(\$ .*)$/gm, '<span class="cmd">$1</span>')
    .replace(/^(# .*)$/gm, '<span class="cmt">$1</span>')
    .replace(/\b(BLOCKED|FAIL|DENIED|Error|ERROR|CrashLoopBackOff|NotReady)\b/g, '<span class="bad">$1</span>')
    .replace(/\b(ALLOWED|PASS|OK|Running|Ready|Succeeded|Healthy|Synced|True)\b/g, '<span class="good">$1</span>');
}

function termHtml(title, body) {
  return `<!doctype html><meta charset="utf-8"><style>
  body{margin:0;background:#e9ecf1;padding:18px;font-family:system-ui,sans-serif}
  .win{background:#1e2228;border-radius:9px;box-shadow:0 6px 24px #0004;overflow:hidden;display:inline-block;min-width:900px;max-width:1500px}
  .bar{background:#2c313a;color:#abb2bf;font-size:13px;padding:8px 14px;display:flex;gap:7px;align-items:center}
  .dot{width:11px;height:11px;border-radius:50%;display:inline-block}
  .t{margin-left:10px}
  pre{margin:0;padding:14px 18px;color:#dcdfe4;font:13px/1.45 "JetBrains Mono","DejaVu Sans Mono",monospace;white-space:pre-wrap;word-break:break-word}
  .cmd{color:#e5c07b;font-weight:700}.cmt{color:#7f848e;font-style:italic}.bad{color:#ff6b75;font-weight:700}.good{color:#98c379}
  </style><div class="win"><div class="bar"><span class="dot" style="background:#ff5f57"></span><span class="dot" style="background:#febc2e"></span><span class="dot" style="background:#28c840"></span><span class="t">${esc(title)}</span></div><pre>${ansiToHtml(body)}</pre></div>`;
}

async function launch(width = 1400, height = 900) {
  const userDataDir = fs.mkdtempSync(path.join(os.tmpdir(), "ccl-shot-"));
  const browser = await puppeteer.launch({
    executablePath: CHROME, headless: true, userDataDir,
    args: ["--no-first-run", "--no-default-browser-check", "--ignore-certificate-errors", "--disable-gpu"],
    defaultViewport: {width, height, deviceScaleFactor: 1},
  });
  return {browser, cleanup: async () => { await browser.close(); fs.rmSync(userDataDir, {recursive: true, force: true}); }};
}

async function main() {
  const [mode, out, a, b] = process.argv.slice(2);
  if (mode === "term") {
    const body = fs.readFileSync(b, "utf8").replace(/\s+$/, "");
    const {browser, cleanup} = await launch(1600, 400);
    try {
      const page = await browser.newPage();
      await page.setContent(termHtml(a, body));
      const el = await page.$(".win");
      await el.screenshot({path: out});
    } finally { await cleanup(); }
  } else if (mode === "url") {
    const o = b ? JSON.parse(b) : {};
    const {browser, cleanup} = await launch(o.width || 1400, o.height || 900);
    try {
      const page = await browser.newPage();
      await page.goto(a, {waitUntil: "networkidle2", timeout: 30000}).catch(() => {});
      if (o.login) {
        await page.waitForSelector("input[name=username], #username", {timeout: 20000});
        await page.type("input[name=username], #username", o.login.user);
        await page.type("input[name=password], #password", o.login.pass);
        await page.keyboard.press("Enter");
        await new Promise(r => setTimeout(r, 2500));
        if (o.after) await page.goto(o.after, {waitUntil: "networkidle2", timeout: 30000}).catch(() => {});
      }
      for (const c of o.click || []) { await page.waitForSelector(c, {timeout: 15000}); await page.click(c); await new Promise(r => setTimeout(r, 800)); }
      if (o.waitFor) await page.waitForSelector(o.waitFor, {timeout: 30000});
      await new Promise(r => setTimeout(r, o.delay ?? 1500));
      if (o.hideText) {  // hide small elements whose text matches (e.g. commit author e-mail)
        await page.evaluate((pats) => {
          for (const el of document.querySelectorAll("body *")) {
            const t = el.textContent || "";
            if (el.children.length <= 3 && t.length < 200 && pats.some(p => t.includes(p))) el.style.visibility = "hidden";
          }
        }, o.hideText);
      }
      if (o.clip) { const el = await page.$(o.clip); await el.screenshot({path: out}); }
      else await page.screenshot({path: out, fullPage: !!o.fullPage});
    } finally { await cleanup(); }
  } else {
    console.error("usage: shot.mjs term|url ...");
    process.exit(2);
  }
  console.log("wrote", out);
}

main().catch(e => { console.error(e); process.exit(1); });
