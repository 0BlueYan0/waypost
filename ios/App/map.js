// What Waypost adds to the web page of BlueMap: it hides the page's own buttons, moves the camera
// for the app and tells the app what happened. The page on the server stays as it is. It has to run
// in the page's own world, or `window.bluemap` could not be read.
(() => {
  const post = (message) => window.webkit?.messageHandlers?.waypost?.postMessage(message);
  const style = document.createElement('style');
  // The markers of the players are outside `#app`.
  style.textContent = '#app{display:none!important}';
  document.documentElement.appendChild(style);

  const wait = (ms) => new Promise((done) => setTimeout(done, ms));
  const manager = () => window.bluemap?.mapViewer?.controlsManager;
  const controls = () => manager()?.controls;
  const following = () => !!controls()?.data?.followingPlayer;
  const current = () => window.bluemap?.mapViewer?.map?.data?.id;

  // Each new order makes the ones still waiting give up.
  let order = 0;
  // While an order runs, the follow comes and goes without anyone having dragged.
  let busy = 0;
  let followed = false;
  // Raised by each unfollow, so that a follow still on its way knows not to start.
  let unfollows = 0;

  // One at a time: BlueMap moves the camera when a map has loaded, which would undo a later order.
  // Nothing runs before BlueMap is there, or the order would be lost.
  let start;
  let queue = new Promise((done) => { start = done; });

  function run(task) {
    const mine = ++order;
    const stale = () => mine !== order;
    busy += 1;
    queue = queue
      .then(() => (stale() ? undefined : task(stale)))
      .catch((error) => console.error('waypost', error))
      .finally(() => {
        busy -= 1;
        if (!busy) followed = following();
      });
    return queue;
  }

  const stop = () => controls()?.stopFollowingPlayerMarker?.();

  window.waypost = {
    show: (map, x, y, z) => run(async (stale) => {
      stop();
      if (map !== current()) await window.bluemap.switchMap(map);
      if (stale() || x === undefined) return;
      stop();
      manager().position.set(x, y, z);
      manager().distance = 250;
    }),
    follow: (uuid, map, asked = unfollows) => run(async (stale) => {
      stop();
      if (map !== current()) {
        // Another map would start from far above; a follow stays as close as it was.
        const distance = manager().distance;
        await window.bluemap.switchMap(map);
        manager().distance = distance;
      }
      // The markers of a map arrive a moment after the map.
      for (let tries = 0; tries < 25; tries += 1) {
        if (stale() || asked !== unfollows) return;
        const marker = window.bluemap.playerMarkerManager?.getPlayerMarker(uuid);
        if (marker && controls()?.followPlayerMarker) {
          controls().followPlayerMarker(marker);
          return;
        }
        await wait(200);
      }
      post('unfollowed');
    }),
    // Not queued as an order, or a change of map still waiting would be dropped.
    unfollow: () => {
      unfollows += 1;
      stop();
      followed = false;
    },
  };

  const loading = setInterval(() => {
    // The markers come after BlueMap has put the camera where the address says.
    if (!current() || !controls() || !window.bluemap.playerMarkerManager) return;
    clearInterval(loading);
    post('ready');
    start();
  }, 200);

  setInterval(() => {
    if (busy) return;
    const now = following();
    if (followed && !now) post('unfollowed');
    followed = now;
  }, 500);

  // A refused tile does not show on the page, so the cookie is asked about.
  setInterval(() => {
    fetch('settings.json', { method: 'HEAD', cache: 'no-store', credentials: 'same-origin' })
      .then((reply) => { if (reply.status === 401) post('unauthorized'); })
      .catch(() => {});
  }, 10000);

  // BlueMap ends a follow for a drag by itself; this is for the choice that is not followed yet.
  let from = null;
  addEventListener('pointerdown', (event) => {
    from = event.isPrimary ? { x: event.clientX, y: event.clientY } : null;
  }, true);
  addEventListener('pointermove', (event) => {
    if (!from || !event.isPrimary || Math.hypot(event.clientX - from.x, event.clientY - from.y) < 5) return;
    from = null;
    post('dragged');
  }, true);
  addEventListener('pointerup', () => { from = null; }, true);
  addEventListener('pointercancel', () => { from = null; }, true);
})();
