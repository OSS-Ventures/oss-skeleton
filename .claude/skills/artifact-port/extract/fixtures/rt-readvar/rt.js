// A runtime: it leaves names on the window (an object, a function, a nested library).
window.React = { version: "18" };
window.ReactDOM = { render() {} };
window.__dcState = function dcState() { return 1; };
var cfg = window.DATA || null;
