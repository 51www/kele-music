const path = require('path');
process.env.NODE_PATH = 'C:/nvm4w/nodejs/node_global/node_modules/@playwright/cli/node_modules';
require('module').Module._initPaths();
const { chromium } = require('playwright');

const OUT = 'e:/www/kele-music/.logs/fix-bottom-inset';
const URL = 'http://127.0.0.1:8123/';

const playlists = [
  ['100首华语民谣，因为懂得...', 99],
  ['老歌人声（试音极品）', 1526],
  ['极致安静 | 安静的生活 哪怕...', 144],
  ['轻音乐 | 耳机里藏着生活的...', 99],
  ['睡眠伴侣 | 选首最合适你的...', 200],
  ['百听不厌（粤语经典翻唱）', 85],
  ['2026全网最火超好听热门...', 120],
  ['深夜电台 · 一个人的城市', 66],
  ['通勤路上循环的歌单', 88],
  ['运动燃脂 BPM160', 55],
  ['爵士小酒馆', 77],
  ['古风 | 一曲江湖', 111],
].map(([name, count], i) => ({
  id: 900001 + i,
  name,
  coverImgUrl: '',
  trackCount: count,
  playCount: 1000 * (i + 1),
  specialType: 0,
}));

const songs = Array.from({ length: 14 }, (_, i) => ({
  id: 800001 + i,
  name: '收藏的单曲 ' + (i + 1),
  duration: 210000,
  fee: 0,
  url: null,
  album: { id: 700001 + i, name: '测试专辑', picUrl: '' },
  artists: [{ id: 600001, name: '测试歌手' }],
}));

const state = {
  ncm_local_favorite_playlists: JSON.stringify(playlists),
  ncm_local_favorite_songs: JSON.stringify(songs),
};

(async () => {
  const browser = await chromium.launch({
    executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe',
  });
  const ctx = await browser.newContext({
    viewport: { width: 390, height: 844 },
    deviceScaleFactor: 3,
    isMobile: true,
    hasTouch: true,
  });
  await ctx.addInitScript((s) => {
    window.localStorage.setItem('app_state.json', JSON.stringify(s));
  }, state);
  const page = await ctx.newPage();
  await page.goto(URL + '#/library', { waitUntil: 'load' });
  await page.waitForTimeout(9000);

  // 单曲页签第一行起播 → 进入播放页
  await page.mouse.click(200, 172);
  await page.waitForTimeout(4000);
  // 从播放页返回（左上角收起箭头）→ 迷你播放条出现
  await page.mouse.click(20, 14);
  await page.waitForTimeout(2500);
  await page.screenshot({ path: path.join(OUT, '20-playing.png') });

  // 回音乐库帧、切「收藏」
  await page.mouse.click(30, 130);
  await page.waitForTimeout(1500);
  await page.mouse.click(112, 130);
  await page.waitForTimeout(1800);

  for (let i = 0; i < 14; i++) {
    await page.mouse.move(195, 600);
    await page.mouse.wheel(0, 600);
    await page.waitForTimeout(100);
  }
  await page.waitForTimeout(1200);
  await page.screenshot({ path: path.join(OUT, '21-fav-bottom-player.png') });
  console.log('done');
  await browser.close();
})();
