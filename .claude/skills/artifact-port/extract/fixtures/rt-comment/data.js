// The page's own code: it publishes its data one task later (a MessageChannel message).
(function () { const c = new MessageChannel(); c.port1.onmessage = () => { window.DATA = [{ id: 1, total: 40 }]; }; c.port2.postMessage(0); })();
