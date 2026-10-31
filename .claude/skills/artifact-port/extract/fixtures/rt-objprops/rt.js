// A runtime that writes the words "data", "state", "props" and "value" on its own objects (as real
// libraries do); only React is a global it leaves.
(function () {
  function Fiber() { this.state = null; this.props = {}; }
  var node = {}; node.data = 1; node.value = 2; node.hidden = false;
  var queue = { data: node };
  window.React = { version: "18", Fiber: Fiber, queue: queue };
})();
