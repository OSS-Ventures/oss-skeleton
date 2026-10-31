(function () { const c = new MessageChannel(); c.port1.onmessage = () => { window.data = [{ id: 1, total: 40 }]; }; c.port2.postMessage(0); })();
