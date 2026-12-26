// End to end test of the NeoForge mod: a real server, three protocol-level players and HTTP calls.
//
//   WAYPOST_E2E_SERVER  folder of an installed NeoForge 21.1.172 server with online-mode=false.
//                       Its Waypost data and player lists are deleted at every run.
//   WAYPOST_E2E_JAVA    java of a Java 21
//   WAYPOST_E2E_JAR     the mod, by default the one in mod/neoforge-1.21.1/build/libs
//   WAYPOST_E2E_PORT    for the mod, by default 8765. Two servers need two to run at once
//
// With BlueMap in its mods folder the map is tested too. That needs `ip: "127.0.0.1"` in
// config/bluemap/webserver.conf and rendered maps of the overworld and the nether, and no others.
//
// Build both mods first: ./gradlew build :neoforge-1.21.1:probeJar
// The second is a probe that stands in for other mods. Run `npm install` in this folder once.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import mineflayer from 'mineflayer';

const here = path.dirname(fileURLToPath(import.meta.url));
const serverDir = required('WAYPOST_E2E_SERVER');
const java = required('WAYPOST_E2E_JAVA');
const jar = process.env.WAYPOST_E2E_JAR ?? builtJar('libs');
const probeJar = builtJar('e2e');
const HTTP_PORT = Number(process.env.WAYPOST_E2E_PORT ?? 8765);
const API = `http://127.0.0.1:${HTTP_PORT}`;
const PUBLIC = 'https://waypost.example';

const at = (...parts) => path.join(serverDir, ...parts);
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

function required(name) {
  const value = process.env[name];
  if (!value) {
    console.error(`Set ${name}. The top of run.mjs says what it is.`);
    process.exit(2);
  }
  return value;
}

function builtJar(folder) {
  const libs = path.join(here, '..', 'neoforge-1.21.1', 'build', folder);
  const jars = fs.existsSync(libs) ? fs.readdirSync(libs).filter((n) => n.endsWith('.jar')) : [];
  if (jars.length !== 1) {
    console.error(`Expected one jar in ${libs}, found ${jars.length}. Build first.`);
    process.exit(2);
  }
  return path.join(libs, jars[0]);
}

let failures = 0;
function check(name, ok, detail) {
  if (!ok) failures++;
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${ok || detail === undefined ? '' : `  | ${JSON.stringify(detail)}`}`);
}

async function until(test, what, ms = 10000) {
  const start = Date.now();
  for (;;) {
    const value = await test();
    if (value) return value;
    if (Date.now() - start > ms) throw new Error(`timed out waiting for ${what}`);
    await sleep(50);
  }
}

// ---- the server ----

const properties = fs.readFileSync(at('server.properties'), 'utf8');
if (!/^online-mode=false$/m.test(properties)) {
  console.error('Refusing to use a server without online-mode=false: this test deletes data.');
  process.exit(2);
}
const gamePort = Number(/^server-port=(\d+)$/m.exec(properties)?.[1] ?? 25565);
const installed = at('mods', 'waypost-e2e.jar');
const installedProbe = at('mods', 'waypost-e2e-probe.jar');
const others = fs.existsSync(at('mods'))
  ? fs.readdirSync(at('mods')).filter((n) => n.endsWith('.jar') && !n.startsWith('waypost-e2e'))
  : [];
if (others.length) console.log(`note: other mods are installed: ${others.join(', ')}`);

const blueMap = others.some((n) => /^bluemap/i.test(n));
if (!blueMap) console.log('note: BlueMap is not installed, so only its absence is tested');

const argsFile = `libraries/net/neoforged/neoforge/21.1.172/${process.platform === 'win32' ? 'win' : 'unix'}_args.txt`;
let server = null;
let log = '';
let allLogs = '';
// logs/debug.log starts over at every start.
let debugLogs = '';

async function startServer() {
  log = '';
  const child = spawn(java, ['-Xmx2G', '-XX:ActiveProcessorCount=3', `@${argsFile}`, 'nogui'], { cwd: serverDir });
  for (const stream of [child.stdout, child.stderr]) {
    stream.on('data', (data) => { log += data; allLogs += data; });
  }
  server = child;
  server.exited = new Promise((done) => child.on('exit', done));
  await until(() => /Done \(/.test(log) || child.exitCode !== null, 'the server to start', 180000);
  if (child.exitCode !== null) throw new Error('the server exited while starting');
  await sleep(500);
}

async function stopServer() {
  if (!server) return;
  const child = server;
  server = null;
  child.stdin.write('stop\n');
  const stopped = await Promise.race([child.exited.then(() => true), sleep(30000).then(() => false)]);
  check('the server stops within 30 seconds', stopped);
  if (!stopped) child.kill();
  await child.exited;
  debugLogs += fs.readFileSync(at('logs', 'debug.log'), 'utf8');
}

async function console_(command) {
  server.stdin.write(`${command}\n`);
  await sleep(1500);
}

// ---- players ----

const bots = {};

async function join(name, locale) {
  // The parser of mineflayer cannot read some recipe packets and would print each of them.
  const bot = mineflayer.createBot({ host: '127.0.0.1', port: gamePort, username: name, version: '1.21.1', auth: 'offline', hideErrors: true });
  bot.seen = [];
  bot.on('message', (message) => bot.seen.push(message));
  bot.on('error', (e) => console.log(name, 'error', e.message));
  bot.gone = false;
  bot.on('end', () => { bot.gone = true; });
  let spawned = false;
  bot.once('spawn', () => { spawned = true; });
  await until(() => spawned, `${name} to join`, 30000);
  if (locale) {
    bot._client.write('settings', {
      locale, viewDistance: 2, chatFlags: 0, chatColors: true, skinParts: 127,
      mainHand: 1, enableTextFiltering: false, enableServerListing: true,
    });
  }
  bots[name] = bot;
  await sleep(1000);
  return bot;
}

async function leave(name) {
  const bot = bots[name];
  delete bots[name];
  bot.quit();
  await until(() => bot.gone, `${name} to leave`);
  await sleep(1500);
}

const texts = (bot) => bot.seen.map((m) => m.toString());
const containing = (bot, needle) => bot.seen.filter((m) => m.toString().includes(needle));
const clear = () => Object.values(bots).forEach((b) => { b.seen.length = 0; });

async function say(name, line, wait = 1500) {
  bots[name].chat(line);
  await sleep(wait);
}

// ---- the phone ----

async function call(token, method, route, body) {
  const response = await fetch(API + route, {
    method,
    headers: token ? { authorization: `Bearer ${token}` } : {},
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  const type = response.headers.get('content-type') ?? '';
  return {
    status: response.status,
    retryAfter: response.headers.get('retry-after'),
    body: type.includes('json') && text ? JSON.parse(text) : text,
  };
}

const links = [];
const tokens = [];

async function pair(name) {
  clear();
  await say(name, '/waypost pair');
  const link = texts(bots[name]).join('\n').match(/https:\/\/waypost\.example\/pair\/[A-Za-z0-9_-]+/)?.[0];
  if (!link) throw new Error(`${name} got no pairing link: ${JSON.stringify(texts(bots[name]))}`);
  links.push(link);
  check(`the link of ${name} can be clicked`, containing(bots[name], '/pair/').some((m) => JSON.stringify(m.json).includes('open_url')),
    containing(bots[name], '/pair/').map((m) => m.json));
  const others_ = Object.keys(bots).filter((n) => n !== name && containing(bots[n], '/pair/').length);
  check(`only ${name} sees their pairing link`, others_.length === 0, others_);
  const page = await call(null, 'GET', link.slice(PUBLIC.length));
  const code = /<p class="code">([2-9A-HJKMNP-Z]{8})</.exec(page.body)?.[1];
  const paired = await call(null, 'POST', '/api/v1/pair', { code, deviceName: `${name} phone` });
  check(`${name} pairs with the link`, paired.status === 200 && paired.body.player.name === name, paired);
  tokens.push(paired.body.token);
  return paired.body.token;
}

/** Follows the stream of a phone. */
function follow(token, after = 0) {
  const phone = { events: [], closed: false };
  const abort = new AbortController();
  phone.stop = () => abort.abort();
  phone.ready = fetch(`${API}/api/v1/stream?after=${after}`, {
    headers: { authorization: `Bearer ${token}` }, signal: abort.signal,
  }).then((response) => {
    phone.status = response.status;
    (async () => {
      let buffer = '';
      const decoder = new TextDecoder();
      try {
        for await (const chunk of response.body) {
          buffer += decoder.decode(chunk, { stream: true });
          const lines = buffer.split('\n');
          buffer = lines.pop();
          for (const line of lines) {
            if (line.startsWith('data: ')) phone.events.push(JSON.parse(line.slice(6)));
          }
        }
      } catch {
        // Aborted or cut off, which is closed either way.
      }
      phone.closed = true;
    })();
  });
  return phone;
}

const history = async (token) => (await call(token, 'GET', '/api/v1/events?limit=200')).body.events;
const matching = (events, type, filter = () => true) => events.filter((e) => e.type === type && filter(e));

function filesContaining(folder, needle) {
  return fs.readdirSync(folder, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => path.join(entry.parentPath, entry.name))
    .filter((file) => fs.readFileSync(file, 'utf8').includes(needle));
}

// ---- preparation ----

const config = at('config', 'waypost.properties');

// A selector condition that is decided anew every time the game reads the selector.
const world = /^level-name=(.+?)\r?$/m.exec(properties)?.[1] ?? 'world';
const datapack = at(world, 'datapacks', 'waypost-e2e');

function installDatapack() {
  fs.mkdirSync(path.join(datapack, 'data', 'wp', 'predicate'), { recursive: true });
  fs.writeFileSync(path.join(datapack, 'pack.mcmeta'), JSON.stringify({ pack: { pack_format: 48, description: 'Waypost e2e' } }));
  fs.writeFileSync(path.join(datapack, 'data', 'wp', 'predicate', 'coin.json'), JSON.stringify({ condition: 'minecraft:random_chance', chance: 0.5 }));
}

function blueMapUrl() {
  const file = at('config', 'bluemap', 'webserver.conf');
  const port = blueMap ? /^\s*port:\s*(\d+)/m.exec(fs.readFileSync(file, 'utf8'))?.[1] : null;
  return `http://127.0.0.1:${port ?? 8100}`;
}

function prepare() {
  fs.rmSync(at('waypost'), { recursive: true, force: true });
  for (const list of ['ops.json', 'whitelist.json', 'banned-players.json', 'banned-ips.json']) {
    fs.writeFileSync(at(list), '[]\n');
  }
  fs.mkdirSync(at('config'), { recursive: true });
  fs.writeFileSync(config, `public-url=${PUBLIC}\nbind=127.0.0.1\nport=${HTTP_PORT}\nretention-days=30\nbluemap-url=${blueMapUrl()}\n`);
  fs.mkdirSync(at('mods'), { recursive: true });
  fs.copyFileSync(jar, installed);
  fs.copyFileSync(probeJar, installedProbe);
  installDatapack();
}

// ---- the tests ----

async function portTaken() {
  console.log('-- the port is taken');
  const blocker = net.createServer((socket) => socket.destroy());
  await new Promise((done, fail) => blocker.once('error', fail).listen(HTTP_PORT, '127.0.0.1', done));
  try {
    await startServer();
    await join('BotA');
    check('players still join', true);
    clear();
    await say('BotA', '/waypost pair');
    check('/waypost pair says that it does not work', containing(bots.BotA, 'Waypost is not running').length === 1, texts(bots.BotA));
    check('the log says why', /Waypost is off[\s\S]*BindException/.test(log));
    await say('BotA', 'still playing');
    await console_('kill BotA');
    check('the game goes on', !/Exception in server tick|Exception caught during firing event/.test(log));
    await leave('BotA');
    await stopServer();
  } finally {
    blocker.close();
  }
}

async function main() {
  console.log('-- the mod');
  await startServer();
  await join('BotA');
  await join('BotB');
  await join('BotC', 'zh_tw');
  // Monsters would add deaths of their own, and the world remembers advancements of earlier runs.
  await console_('gamerule doMobSpawning false');
  await console_('kill @e[type=!player]');
  await console_('advancement revoke BotB everything');

  // Nobody has paired: nothing of this may be kept.
  await say('BotB', '/msg BotC unpaired-secret-1');
  await say('BotC', '/tell BotB unpaired-secret-2');

  const a = await pair('BotA');
  const phoneA = follow(a);
  await phoneA.ready;
  await sleep(1000);

  const status = await call(a, 'GET', '/api/v1/status');
  check('status lists who is online', status.status === 200
    && status.body.online.map((p) => p.name).sort().join() === 'BotA,BotB,BotC'
    && status.body.server.name === 'A Minecraft Server', status.body);
  // Offline players have no skin.
  const skins = await call(a, 'GET', '/api/v1/skins');
  check('skins leave out players without one', skins.status === 200 && JSON.stringify(skins.body) === '{"skins":{}}', skins);
  const noToken = await call(null, 'GET', '/api/v1/skins');
  check('skins need a token', noToken.status === 401, noToken);
  check('the start of the server is on the timeline', matching(phoneA.events, 'server_start').length === 1);
  for (const name of ['BotA', 'BotB', 'BotC']) {
    check(`${name} joining appears once`, matching(phoneA.events, 'join', (e) => e.player.name === name).length === 1);
  }

  await say('BotB', 'hello from the game');
  check('public chat appears once', matching(phoneA.events, 'chat', (e) => e.text === 'hello from the game' && e.source === 'game' && e.player.name === 'BotB').length === 1, phoneA.events);

  await console_('kill BotB');
  const deaths = matching(phoneA.events, 'death', (e) => e.player.name === 'BotB');
  check('a death appears once, with its translation key', deaths.length === 1
    && deaths[0].key === 'death.attack.genericKill' && deaths[0].args?.[0] === 'BotB' && deaths[0].text === 'BotB was killed', deaths);

  await console_('advancement grant BotB only minecraft:story/mine_stone');
  const earned = matching(phoneA.events, 'advancement');
  check('an announced advancement appears once', earned.length === 1 && earned[0].text === 'Stone Age'
    && earned[0].key === 'advancements.story.mine_stone.title', earned);
  await console_('advancement grant BotB only minecraft:recipes/misc/charcoal');
  check('a recipe unlock does not appear', matching(phoneA.events, 'advancement').length === 1);

  await console_('gamerule announceAdvancements false');
  await console_('advancement grant BotB only minecraft:story/upgrade_tools');
  await console_('gamerule announceAdvancements true');
  check('advancements stay off the timeline while not announced', matching(phoneA.events, 'advancement').length === 1);
  await console_('gamerule showDeathMessages false');
  await console_('kill BotB');
  await console_('gamerule showDeathMessages true');
  await console_('team add quiet');
  await console_('team modify quiet deathMessageVisibility never');
  await console_('team join quiet BotB');
  await console_('kill BotB');
  await console_('team remove quiet');
  check('deaths the game does not announce do not appear', matching(phoneA.events, 'death').length === 1, matching(phoneA.events, 'death'));

  // ---- from the app into the game ----
  clear();
  const sent = await call(a, 'POST', '/api/v1/chat', { text: 'hi from the phone' });
  await sleep(1500);
  check('the app sends public chat', sent.status === 202, sent);
  for (const name of ['BotA', 'BotB', 'BotC']) {
    check(`${name} sees the message from the app once`, containing(bots[name], '[手機] BotA: hi from the phone').length === 1, texts(bots[name]));
  }
  const chats = matching(await history(a), 'chat', (e) => e.text === 'hi from the phone');
  check('public chat from the app is stored once', chats.length === 1 && chats[0].source === 'app', chats);
  check('public chat from the app is streamed once', matching(phoneA.events, 'chat', (e) => e.text === 'hi from the phone').length === 1);

  clear();
  const whispered = await call(a, 'POST', '/api/v1/msg', { to: 'BotB', text: 'app-secret' });
  await sleep(1500);
  const got = containing(bots.BotB, 'app-secret');
  check('BotB gets the private message from the app, in the vanilla style', whispered.status === 202 && got.length === 1
    && got[0].translate === 'commands.message.display.incoming' && Boolean(got[0].italic) && got[0].color === 'gray',
  got.map((m) => m.json));
  check('nobody else sees it', containing(bots.BotA, 'app-secret').length === 0 && containing(bots.BotC, 'app-secret').length === 0);
  check('a private message from the app is stored once', matching(await history(a), 'msg', (e) => e.text === 'app-secret').length === 1);

  // ---- /msg in the game ----
  const c = await pair('BotC');
  const phoneC = follow(c);
  await phoneC.ready;
  // A phone that has not sent anything yet, so exactly its sixth message is one too many.
  const burst = [];
  for (let i = 1; i <= 6; i++) burst.push(await call(c, 'POST', '/api/v1/chat', { text: `burst ${i}` }));
  check('five messages at once are accepted', burst.slice(0, 5).every((r) => r.status === 202), burst);
  const wait = Number(burst[5].retryAfter);
  check('the sixth is told how many seconds to wait', burst[5].status === 429 && Number.isInteger(wait) && wait >= 1 && wait <= 10, burst[5]);
  await sleep(1500);
  clear();
  await say('BotB', '/msg BotA game-secret');
  check('the game still delivers /msg', containing(bots.BotA, 'game-secret').length === 1 && containing(bots.BotB, 'game-secret').length === 1);
  await say('BotB', '/tell BotA tell-secret');
  await say('BotB', '/w BotA w-secret');
  for (const text of ['game-secret', 'tell-secret', 'w-secret']) {
    check(`${text} reaches the receiver's phone once`, matching(phoneA.events, 'msg', (e) => e.text === text && e.player.name === 'BotB' && e.to.name === 'BotA' && e.source === 'game').length === 1);
    // In any kind of event, not only as a msg.
    check(`${text} does not reach a third phone`, !JSON.stringify(phoneC.events).includes(text)
      && !JSON.stringify(await history(c)).includes(text));
  }
  // Selectors need an operator.
  await console_('op BotA');
  await say('BotA', '/msg @a to-everyone-selector');
  await console_('deop BotA');
  const spread = matching(phoneA.events, 'msg', (e) => e.text === 'to-everyone-selector');
  check('/msg @a is kept per receiver, not for the sender themself', spread.map((e) => e.to.name).sort().join() === 'BotB,BotC', spread);
  check('the other receiver sees only their own', matching(phoneC.events, 'msg', (e) => e.text === 'to-everyone-selector').map((e) => e.to.name).join() === 'BotC');

  // A random selector picks again when the game sends the message, so nothing may be recorded.
  await console_('op BotA');
  clear();
  for (let i = 0; i < 12; i++) {
    await say('BotA', `/msg @r random-secret-${i}`, 150);
    await say('BotA', `/msg @a[sort = random,limit=1] sorted-secret-${i}`, 150);
  }
  await sleep(1500);
  await console_('deop BotA');
  check('the game delivers messages to random players', ['BotA', 'BotB', 'BotC']
    .some((n) => containing(bots[n], 'random-secret-').length > 0));
  for (const prefix of ['random-secret-', 'sorted-secret-']) {
    const stored_ = JSON.stringify([await history(a), await history(c)]);
    check(`no phone sees ${prefix}*`, !stored_.includes(prefix) && filesContaining(at('waypost'), prefix).length === 0);
  }

  // So does a condition from a datapack, without the selector sorting at random.
  await console_('op BotA');
  clear();
  for (let i = 0; i < 20; i++) {
    await say('BotA', `/msg @a[predicate=wp:coin,name=!BotA] chance-secret-${i}`, 150);
  }
  await sleep(1500);
  const lucky = containing(bots.BotB, 'chance-secret-').length;
  check('the condition picks some messages for a player and not others', lucky > 0 && lucky < 20, lucky);
  check('no phone sees chance-secret-*', !JSON.stringify([await history(a), await history(c)]).includes('chance-secret-')
    && filesContaining(at('waypost'), 'chance-secret-').length === 0);

  // A selector inside the message is resolved anew too, so the phone gets what was typed.
  clear();
  await say('BotA', '/msg BotB typed-secret @r');
  await console_('deop BotA');
  check('the game resolves a selector inside a message', containing(bots.BotB, 'typed-secret Bot').length === 1, texts(bots.BotB));
  const typed = matching(await history(a), 'msg', (e) => e.text.startsWith('typed-secret'));
  check('the phone gets the message as it was typed', typed.length === 1 && typed[0].text === 'typed-secret @r' && typed[0].to.name === 'BotB', typed);

  // ---- what other mods do ----
  clear();
  await say('BotB', 'cancel-chat team only');
  check('the probe cancels chat', containing(bots.BotC, 'team only').length === 0, texts(bots.BotC));
  check('cancelled chat is not recorded', !JSON.stringify(await history(a)).includes('team only'));
  await say('BotB', '/msg BotA cancel-command-secret');
  check('the probe cancels the command', containing(bots.BotA, 'cancel-command-secret').length === 0);
  check('a cancelled command is left alone', !JSON.stringify(await history(a)).includes('cancel-command-secret'));
  await console_('probe-fake-player');
  check('the probe acts as a fake player', log.includes('fake player events posted'));
  const fake = (await history(a)).filter((e) => e.player?.name === 'ProbeFake');
  check('a fake player is not on the timeline', fake.length === 0, fake);

  clear();
  await say('BotB', '/msg Nobody lost-secret');
  check('an unknown name is answered as usual', bots.BotB.seen.some((m) => m.json && JSON.stringify(m.json).includes('argument.entity.notfound')), bots.BotB.seen.map((m) => m.json));
  await console_('msg BotA console-secret');
  check('the console is not recorded', matching(await history(a), 'msg', (e) => e.text === 'console-secret').length === 0);

  await leave('BotA');
  check('leaving appears once', matching(phoneA.events, 'leave', (e) => e.player.name === 'BotA').length === 1);
  check('status follows logouts at once', !(await call(a, 'GET', '/api/v1/status')).body.online.some((p) => p.name === 'BotA'));
  clear();
  await say('BotB', '/msg BotA offline-secret');
  check('/msg to an offline paired player shows the vanilla line', containing(bots.BotB, 'offline-secret').length === 1
    && containing(bots.BotB, 'offline-secret')[0].translate === 'commands.message.display.outgoing', texts(bots.BotB));
  check('the sender is not told that there is no such player', !bots.BotB.seen.some((m) => JSON.stringify(m.json).includes('argument.entity')));
  check('the offline player gets it on the phone once', matching(phoneA.events, 'msg', (e) => e.text === 'offline-secret').length === 1);
  await console_('op BotB');
  clear();
  await say('BotB', '/msg BotA later-secret @r');
  await console_('deop BotB');
  check('the line shown for an offline receiver is what was typed', containing(bots.BotB, 'later-secret @r').length === 1, texts(bots.BotB));
  const later = matching(phoneA.events, 'msg', (e) => e.text.startsWith('later-secret'));
  check('the offline receiver gets it as it was typed', later.length === 1 && later[0].text === 'later-secret @r', later);
  // The game reads a quoted name as the name.
  for (const [quote, kind] of [['"', 'double'], ["'", 'single']]) {
    clear();
    await say('BotB', `/msg ${quote}BotA${quote} quoted-secret-${kind}`);
    const lines = containing(bots.BotB, `quoted-secret-${kind}`);
    check(`/msg with a name in ${kind} quotes to an offline paired player shows the vanilla line`, lines.length === 1
      && lines[0].translate === 'commands.message.display.outgoing', texts(bots.BotB));
    const quoted = matching(phoneA.events, 'msg', (e) => e.text === `quoted-secret-${kind}`);
    check(`a name in ${kind} quotes reaches the phone once`, quoted.length === 1 && quoted[0].to.name === 'BotA', quoted);
  }
  await join('BotA');

  // ---- commands, in the language of the client ----
  clear();
  await say('BotC', '/waypost devices');
  check('a Chinese client is answered in Chinese', containing(bots.BotC, '配對的裝置').length === 1, texts(bots.BotC));
  const idOfC = texts(bots.BotC).join('\n').match(/^([0-9a-f]{8}) /m)?.[1];
  clear();
  await say('BotB', `/waypost devices revoke ${idOfC}`);
  check('nobody can remove the device of another player', containing(bots.BotB, 'no device with that id').length === 1
    && (await call(c, 'GET', '/api/v1/status')).status === 200, texts(bots.BotB));

  // ---- whitelist and bans ----
  await console_('whitelist on');
  check('a player off the whitelist is refused', (await call(c, 'GET', '/api/v1/status')).status === 403);
  await console_('whitelist add BotC');
  check('a listed player is allowed', (await call(c, 'GET', '/api/v1/status')).status === 200);
  await console_('op BotA');
  check('an admin is allowed like in the game', (await call(a, 'GET', '/api/v1/status')).status === 200);
  await console_('deop BotA');
  await console_('whitelist off');

  await console_('ban BotA');
  delete bots.BotA;
  check('a banned player gets 403', (await call(a, 'GET', '/api/v1/status')).status === 403);
  const banned = Date.now();
  await until(() => phoneA.closed, 'the stream of the banned player to close', 16000).catch(() => {});
  check('the stream of a banned player closes within 15 seconds', phoneA.closed, Date.now() - banned);
  await console_('pardon BotA');
  await join('BotA');
  check('a pardoned player is allowed again', (await call(a, 'GET', '/api/v1/status')).status === 200);

  const followC = follow(c);
  await followC.ready;
  clear();
  await say('BotC', `/waypost devices revoke ${idOfC}`);
  check('a player removes their device', containing(bots.BotC, '已撤銷').length === 1, texts(bots.BotC));
  check('a removed device gets 401', (await call(c, 'GET', '/api/v1/status')).status === 401);
  await until(() => followC.closed, 'the stream of the removed device to close', 16000).catch(() => {});
  check('the stream of a removed device closes', followC.closed);
  phoneA.stop();
  phoneC.stop();

  // A folder where the temporary file goes makes saving fail.
  const b = await pair('BotB');
  clear();
  await say('BotB', '/waypost devices');
  const idOfB = texts(bots.BotB).join('\n').match(/^([0-9a-f]{8}) /m)?.[1];
  fs.mkdirSync(at('waypost', 'devices.json.tmp'));
  clear();
  await say('BotB', `/waypost devices revoke ${idOfB}`);
  check('a removal that cannot be saved says that the device comes back',
    containing(bots.BotB, 'comes back after a restart').length === 1, texts(bots.BotB));
  check('that device is refused right away', (await call(b, 'GET', '/api/v1/status')).status === 401);
  fs.rmdirSync(at('waypost', 'devices.json.tmp'));

  // ---- names that changed ----
  // Offline mode ties the UUID to the name, so a rename is made by changing the stored name.
  for (const name of Object.keys(bots)) await leave(name);
  await stopServer();
  const stored = () => JSON.parse(fs.readFileSync(at('waypost', 'devices.json'), 'utf8'));
  const events = fs.readdirSync(at('waypost', 'events'));
  check('the stop of the server is on the timeline', events.filter((n) => n.startsWith('events-'))
    .some((n) => fs.readFileSync(at('waypost', 'events', n), 'utf8').includes('"server_stop"')), events);
  for (const text of ['unpaired-secret-1', 'unpaired-secret-2', 'lost-secret', 'console-secret']) {
    check(`${text} is nowhere in the data folder`, filesContaining(at('waypost'), text).length === 0, filesContaining(at('waypost'), text));
  }
  const rewrite = (name) => {
    const data = stored();
    data.players.find((p) => p.name === 'BotA' || p.name === 'OldName' || p.name === 'BotC').name = name;
    fs.writeFileSync(at('waypost', 'devices.json'), JSON.stringify(data));
  };

  rewrite('OldName');
  fs.writeFileSync(config, `public-url=\nbind=127.0.0.1\nport=${HTTP_PORT}\nretention-days=30\n`);
  await startServer();
  await join('BotA');
  check('a login updates the name of a paired player', stored().players.some((p) => p.name === 'BotA'), stored().players);
  clear();
  await say('BotA', '/waypost pair');
  check('without a public address /waypost pair says what to set', containing(bots.BotA, 'public-url').length === 1
    && containing(bots.BotA, '/pair/').length === 0, texts(bots.BotA));
  await leave('BotA');
  await stopServer();

  // The paired player is stored as BotC, and then someone without a phone logs in with that name.
  rewrite('BotC');
  await startServer();
  await join('BotC');
  await join('BotB');
  await leave('BotC');
  clear();
  await say('BotB', '/msg BotC for-the-new-owner');
  check('a name seen on someone else no longer reaches the old owner',
    matching(await history(a), 'msg', (e) => e.text === 'for-the-new-owner').length === 0
    && bots.BotB.seen.some((m) => JSON.stringify(m.json).includes('argument.entity')), texts(bots.BotB));
  await leave('BotB');
  await stopServer();
}

async function map(token) {
  if (!blueMap) {
    const none = await call(token, 'GET', '/api/v1/map');
    check('without BlueMap there is no map', none.status === 404 && none.body.error === 'no_map', none);
    return;
  }
  // BlueMap starts its web server some time after the game is ready.
  const found = await until(async () => {
    const answer = await call(token, 'GET', '/api/v1/map');
    return answer.status === 200 && answer.body.players.length === 2 && answer;
  }, 'BlueMap to show both players', 60000);
  check('the maps are listed', found.body.maps.map((m) => m.id).sort().join() === 'world,world_the_nether', found.body.maps);
  const where = (body, name) => body.players.find((p) => p.name === name)?.map;
  check('both players are on the overworld', where(found.body, 'BotA') === 'world' && where(found.body, 'BotB') === 'world', found.body.players);
  // Something to stand on: the game kicks bots that hang in the air.
  await console_('execute in minecraft:the_nether run forceload add 8 8');
  await console_('execute in minecraft:the_nether run fill 7 100 7 9 102 9 minecraft:air');
  await console_('execute in minecraft:the_nether run fill 7 99 7 9 99 9 minecraft:stone');
  await console_('execute in minecraft:the_nether run tp BotB 8 100 8');
  await console_('execute in minecraft:the_nether run forceload remove 8 8');
  const moved = await until(async () => {
    const { body } = await call(token, 'GET', '/api/v1/map');
    return where(body, 'BotB') === 'world_the_nether' && body;
  }, 'BotB to be on the map of the nether').catch(() => null);
  check('a player in the nether is on its map, the other one is not', moved && where(moved, 'BotA') === 'world', moved);

  const session = await call(token, 'POST', '/api/v1/map/session');
  check('the app gets a cookie for the map', session.status === 200 && session.body.cookie.length === 43, session.status);
  tokens.push(session.body.cookie);
  const open = (route, cookie = session.body.cookie) => fetch(API + route, { headers: cookie ? { cookie: `waypost_map=${cookie}` } : {} });
  check('the map needs the cookie', (await open('/map/', null)).status === 401 && (await open('/map/', 'x'.repeat(43))).status === 401);
  check('the cookie opens nothing else', (await open('/api/v1/status')).status === 401);
  const page = await open('/map/');
  check('the page of BlueMap comes through', page.status === 200 && (await page.text()).includes('BlueMap'), page.status);
  check('caches on the way may not keep it', /^private/.test(page.headers.get('cache-control') ?? ''), page.headers.get('cache-control'));
  const tiles = at('bluemap', 'web', 'maps', 'world', 'tiles', '1');
  const file = fs.readdirSync(tiles, { recursive: true }).find((n) => n.endsWith('.png'));
  const tile = await open(`/map/maps/world/tiles/1/${file.replaceAll('\\', '/')}`);
  const bytes = Buffer.from(await tile.arrayBuffer());
  check('a tile comes through unchanged', tile.status === 200 && bytes.equals(fs.readFileSync(path.join(tiles, file))), [file, tile.status, bytes.length]);
  // Not with fetch, which resolves the dots before it sends the path.
  const outside = await new Promise((done, fail) => {
    http.get({
      host: '127.0.0.1', port: HTTP_PORT, path: '/map/%2e%2e/%2e%2e/server.properties', headers: { cookie: `waypost_map=${session.body.cookie}` },
    }, async (response) => {
      let body = '';
      for await (const part of response) body += part;
      done({ status: response.statusCode, path: response.req.path, body });
    }).on('error', fail);
  });
  // The answer of the mod itself, so the path did not get to BlueMap.
  check('nothing outside the map can be read', outside.status === 404 && outside.path.includes('%2e%2e') && outside.body === '{"error":"not_found"}', outside);
}

/** The mod does not connect to this machine, so nothing here can reach a notification service. */
async function notifications(token, other) {
  let connections = 0;
  const bark = net.createServer((socket) => { connections++; socket.destroy(); });
  await new Promise((done, fail) => bark.once('error', fail).listen(0, '127.0.0.1', done));
  try {
    const url = `https://127.0.0.1:${bark.address().port}/WaypostEndToEndKey`;
    tokens.push('WaypostEndToEndKey');
    const off = await call(token, 'GET', '/api/v1/push');
    check('notifications start off', off.status === 200 && JSON.stringify(off.body) === '{"methods":["bark"],"state":"off"}', off);
    const plain = await call(token, 'POST', '/api/v1/push/test', { method: 'bark', url: url.replace('https', 'http'), language: 'en' });
    check('an address without https is refused', plain.status === 400 && plain.body.error === 'bad_url', plain);
    const tested = await call(token, 'POST', '/api/v1/push/test', { method: 'bark', url, language: 'en' });
    check('a test to an address inside the network fails', tested.status === 502 && tested.body.error === 'push_failed', tested);

    const settings = { method: 'bark', url, language: 'zh-Hant', msg: true, mention: true, follow: false, death: false, advancement: false, followed: [] };
    check('the settings are kept', (await call(token, 'PUT', '/api/v1/push', settings)).status === 204);
    const on = await call(token, 'GET', '/api/v1/push');
    check('the phone gets its settings back', on.body.state === 'on' && Object.entries(settings).every(([k, v]) => JSON.stringify(on.body[k]) === JSON.stringify(v)), on.body);
    check('another phone does not', (await call(other, 'GET', '/api/v1/push')).body.state === 'off');

    await leave('BotA');
    await say('BotB', '/msg BotA push-secret');
    // Longer than until the first time it tries again.
    await sleep(7000);
    check('the message is on the phone all the same', matching(await history(token), 'msg', (e) => e.text === 'push-secret').length === 1);
    check('nothing connected to the address inside the network', connections === 0, connections);

    check('notifications can be turned off', (await call(token, 'DELETE', '/api/v1/push')).status === 204
      && (await call(token, 'GET', '/api/v1/push')).body.state === 'off');
    check('the address of Bark is deleted', filesContaining(at('waypost'), 'WaypostEndToEndKey').length === 0, filesContaining(at('waypost'), 'WaypostEndToEndKey'));
  } finally {
    bark.close();
  }
}

async function mapAndNotifications() {
  console.log('-- the map and notifications');
  prepare();
  await startServer();
  await join('BotA');
  await join('BotB');
  // An earlier run may have left a player in the nether.
  await console_('execute in minecraft:overworld run spreadplayers 8 8 1 8 false BotA BotB');
  const a = await pair('BotA');
  const b = await pair('BotB');
  await map(a);
  await notifications(a, b);
  await leave('BotB');
  await stopServer();
}

try {
  prepare();
  await portTaken();
  await main();
  await mapAndNotifications();

  // ---- what the server log may not contain ----
  const everything = allLogs + debugLogs;
  check('logs/debug.log was read', debugLogs.includes('Waypost listens on'));
  for (const link of links) check('the pairing link is not in the server log', !everything.includes(link.split('/pair/')[1]));
  check('no token, cookie or address of Bark is in the server log', tokens.length === (blueMap ? 7 : 6) && tokens.every((t) => !everything.includes(t)));
  const leaked = ['app-secret', 'game-secret', 'tell-secret', 'w-secret', 'to-everyone-selector', 'offline-secret',
    'unpaired-secret-1', 'unpaired-secret-2', 'for-the-new-owner', 'random-secret-', 'sorted-secret-',
    'cancel-command-secret', 'chance-secret-', 'typed-secret', 'later-secret',
    'quoted-secret-', 'push-secret'].filter((t) => everything.includes(t));
  check('no private message is in the server log', leaked.length === 0, leaked);
  const errors = allLogs.split('\n').filter((l) => /\/(ERROR|WARN)\] \[Waypost\//.test(l) && !/Waypost is off|Cannot start Waypost|Cannot save that a device was removed/.test(l));
  check('no other Waypost errors or warnings are logged', errors.length === 0, errors.slice(0, 5));
} catch (e) {
  failures++;
  console.log('ERROR', e.stack);
} finally {
  for (const bot of Object.values(bots)) bot.quit();
  await stopServer();
  // Outside the repository, so that it cannot be committed.
  fs.writeFileSync(at('waypost-e2e.log'), allLogs);
  for (const list of ['ops.json', 'whitelist.json', 'banned-players.json']) fs.writeFileSync(at(list), '[]\n');
  fs.rmSync(installed, { force: true });
  fs.rmSync(installedProbe, { force: true });
  fs.rmSync(datapack, { recursive: true, force: true });
  fs.rmSync(at('waypost', 'devices.json.tmp'), { recursive: true, force: true });
  console.log(failures ? `FAILED ${failures}` : 'ALL PASS');
  process.exit(failures ? 1 : 0);
}
