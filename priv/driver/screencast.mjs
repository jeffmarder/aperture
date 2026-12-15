// Mirrors the page as JPEG frames, over the DevTools connection Playwright already has. Adapted from
// Prism's operator broker (see docs/lineage.md). Frames go to a directory as frame-00000.jpg and
// so on, and the newest is also latest.jpg. Each frame must be acknowledged or the stream stalls.
// The login happens in another browser context and is never in these frames.
import fs from 'node:fs';
import path from 'node:path';

const MAX_FRAMES = 5000;

export function makeScreencast(dir) {
  fs.mkdirSync(dir, { recursive: true });
  let count = 0;
  let stop = async () => {};
  return {
    // Follows `page` from now on, and no longer the page it followed before.
    async follow(page) {
      await stop();
      const client = await page.context().newCDPSession(page);
      client.on('Page.screencastFrame', async (frame) => {
        try {
          const bytes = Buffer.from(frame.data, 'base64');
          if (count < MAX_FRAMES) fs.writeFileSync(path.join(dir, 'frame-' + String(count++).padStart(5, '0') + '.jpg'), bytes);
          fs.writeFileSync(path.join(dir, 'latest.tmp'), bytes);
          fs.renameSync(path.join(dir, 'latest.tmp'), path.join(dir, 'latest.jpg'));
        } catch { /* keep streaming */ }
        try { await client.send('Page.screencastFrameAck', { sessionId: frame.sessionId }); } catch { /* the page may have gone */ }
      });
      await client.send('Page.startScreencast', { format: 'jpeg', quality: 60, maxWidth: 1280, maxHeight: 1280, everyNthFrame: 1 });
      stop = async () => {
        try { await client.send('Page.stopScreencast'); } catch { /* */ }
        try { await client.detach(); } catch { /* */ }
      };
    },
  };
}
