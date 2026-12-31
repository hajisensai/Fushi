// 无头 Chrome 逐帧渲染。用法：node render.mjs shot <工作目录> <采样数> <秒…>
//                           node render.mjs film <工作目录> <采样数> <任务.json>   任务 = {w, step, jobs: [{out, a, z}]}
import puppeteer from 'puppeteer-core';
import http from 'node:http'; import fs from 'node:fs'; import path from 'node:path'; import {spawn} from 'node:child_process'; import {fileURLToPath} from 'node:url';
const [mode, work, samples, ...rest] = process.argv.slice(2), tool = path.dirname(fileURLToPath(import.meta.url));
const types = {'.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json', '.jpg': 'image/jpeg', '.png': 'image/png'};
let ff; const plan = mode === 'film' ? JSON.parse(fs.readFileSync(rest[0], 'utf8')) : {w: 1920, step: 1}, W = plan.w, H = W * 9 / 16;
const server = http.createServer((q, r) => {
  if (q.method === 'POST') {            // 页面把每帧原始像素发回来，直接喂给 ffmpeg
    const c = []; q.on('data', d => c.push(d));
    q.on('end', () => { if (ff.stdin.write(Buffer.concat(c))) r.end(); else ff.stdin.once('drain', () => r.end()); });
    return;
  }
  const u = decodeURIComponent(q.url.split('?')[0]);
  const f = u.startsWith('/work/') ? path.join(work, u.slice(6)) : path.join(tool, u === '/' ? 'index.html' : u);
  fs.readFile(f, (e, d) => { if (e) { r.statusCode = 404; return r.end(); } r.setHeader('content-type', types[path.extname(f)] || 'application/octet-stream'); r.end(d); });
}).listen(0, '127.0.0.1');
await new Promise(r => server.once('listening', r));
const chrome = process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
// 渲染是低优先级后台活，电脑忙时浏览器起得慢，默认的 30 秒会误判成起不来
const b = await puppeteer.launch({executablePath: chrome, headless: true, timeout: 180000, protocolTimeout: 1800000, args: ['--use-angle=d3d11', '--enable-gpu', '--ignore-gpu-blocklist', '--window-size=1920,1080']});
try {
  const g = await b.newPage(); let fail; const died = new Promise((_, j) => fail = j); died.catch(() => {});
  g.on('console', m => /error|warn/i.test(m.type()) && console.log(m.text().slice(0, 400)));
  g.on('pageerror', e => fail(new Error('页面报错 ' + String(e.stack || e).slice(0, 600))));
  // 几个浏览器同时冷启动时，Chrome 偶尔会把新标签页的第一次载入取消掉（ERR_ABORTED）。这时页面还没跑，重开没有副作用；别的错误照样抛
  for (let n = 1; ; n++) {
    try { await g.goto(`http://127.0.0.1:${server.address().port}/?w=${W}&step=${plan.step}`, {timeout: 180000}); break; }
    catch (e) { if (n === 3 || !String(e.message).includes('ERR_ABORTED')) throw e; console.log(`页面第 ${n} 次载入被浏览器取消，重开`); }
  }
  await Promise.race([g.waitForFunction('window.ready', {timeout: 180000}), died]);
  if (mode === 'shot') {
    fs.mkdirSync(path.join(work, 'shots'), {recursive: true});
    for (const t of rest) { const d = await Promise.race([g.evaluate((t, n) => window.shot(t, n), +t, +samples), died]); fs.writeFileSync(path.join(work, 'shots', (+t).toFixed(2).padStart(5, '0') + '.jpg'), Buffer.from(d.split(',')[1], 'base64')); }
  } else for (const {out, a, z} of plan.jobs) {
    const t0 = Date.now(), tmp = out + '.tmp.mp4';
    ff = spawn('ffmpeg', ['-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', `${W}x${H}`, '-r', String(60 / plan.step), '-i', '-', '-vf', 'vflip,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p', '-c:v', 'h264_nvenc', '-preset', 'p7', '-rc', 'vbr', '-cq', '16', '-b:v', '0', '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709', '-color_range', 'tv', tmp], {stdio: ['pipe', 'inherit', 'inherit']});
    await Promise.race([g.evaluate((a, z, n) => window.run(a, z, n), a, z, +samples), died]);
    ff.stdin.end(); const code = await new Promise(r => ff.on('close', r)); if (code) throw new Error('ffmpeg 退出码 ' + code);
    fs.renameSync(tmp, out);          // 先写临时名：中途断掉不会留下半截文件冒充缓存
    console.log(`${path.basename(out)} ${Math.ceil((z - a) / plan.step)} 帧 ${((Date.now() - t0) / 1000).toFixed(0)} 秒`);
  }
} finally { await b.close(); server.close(); }
