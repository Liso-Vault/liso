// SPDX-License-Identifier: AGPL-3.0-only
// Web Push service worker for agent approvals (packages/liso_push, plan 2026-12-04 §6.5).
//
// Registered by the app only when the user turns on approvals for this browser. It does nothing
// else: no fetch handler, no caching. Pushes are content-free wake-ups, RFC 8291 encrypted by
// Liso Cloud and decrypted by the browser:
//   {t: "aa", id}  an approval is waiting: show the same generic notification (the app fetches
//                  and decrypts the request itself after unlock).
//   {t: "ac", id}  that approval was answered elsewhere, cancelled or expired: close its
//                  notification. Shows nothing (the browser may allow only a few such silent
//                  pushes before showing its own "updated in the background" notice).
//
// Messages to app windows: {source: "liso-push", kind: "message" | "opened" | "subscription", t, id}.
// With no window open, a click opens "./?liso_push=<id>" (read by WebLisoPush.initialMessage).
'use strict';

var TITLE = 'Liso';
var BODY = 'An AI agent is asking for access. Tap to review.';
var ID_PATTERN = /^[A-Za-z0-9_.:\-]{1,128}$/;
var TYPES = { aa: true, ac: true };

function parse(data) {
  try {
    var o = data ? data.json() : null;
    if (o && TYPES[o.t] === true && typeof o.id === 'string' && ID_PATTERN.test(o.id)) {
      return { t: o.t, id: o.id };
    }
  } catch (_) {}
  return null;
}

function windows() {
  return self.clients.matchAll({ type: 'window', includeUncontrolled: true });
}

function post(list, msg) {
  list.forEach(function (c) {
    c.postMessage(Object.assign({ source: 'liso-push' }, msg));
  });
}

self.addEventListener('install', function () {
  self.skipWaiting();
});

self.addEventListener('activate', function (event) {
  event.waitUntil(self.clients.claim());
});

self.addEventListener('push', function (event) {
  var msg = parse(event.data);
  if (!msg) return;
  if (msg.t === 'ac') {
    event.waitUntil(
      Promise.all([
        self.registration.getNotifications({ tag: msg.id }).then(function (shown) {
          shown.forEach(function (n) {
            n.close();
          });
        }),
        windows().then(function (list) {
          post(list, { kind: 'message', t: msg.t, id: msg.id });
        }),
      ])
    );
    return;
  }
  event.waitUntil(
    windows().then(function (list) {
      post(list, { kind: 'message', t: msg.t, id: msg.id });
      return self.registration.showNotification(TITLE, {
        body: BODY,
        tag: msg.id,
        icon: 'icons/Icon-192.png',
        badge: 'icons/Icon-192.png',
        data: msg,
      });
    })
  );
});

self.addEventListener('notificationclick', function (event) {
  var msg = event.notification.data;
  event.notification.close();
  if (!msg || typeof msg.id !== 'string' || !ID_PATTERN.test(msg.id)) return;
  event.waitUntil(
    windows().then(function (list) {
      var client = list.find(function (c) {
        return 'focus' in c;
      });
      if (client) {
        post([client], { kind: 'opened', t: msg.t || 'aa', id: msg.id });
        return client.focus();
      }
      var url = new URL('./?liso_push=' + encodeURIComponent(msg.id), self.registration.scope);
      return self.clients.openWindow(url.href);
    })
  );
});

// The browser rotated or dropped the subscription: tell open windows so the app re-registers
// and sends the new endpoint to the server.
self.addEventListener('pushsubscriptionchange', function (event) {
  event.waitUntil(
    windows().then(function (list) {
      post(list, { kind: 'subscription' });
    })
  );
});
