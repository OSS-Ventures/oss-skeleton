// A runtime: it leaves names on the window (an object, a function, a nested library).
window.React = { version: "18" };
window.ReactDOM = { render() {} };
window.__dcState = function dcState() { return 1; };
// the app sets window.DATA before mounting
