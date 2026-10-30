// A dedicated worker that tries to reach a host the page names, then says it did.
self.onmessage = (event) => {
  fetch(event.data).catch(() => {});
  self.postMessage("ran");
};
