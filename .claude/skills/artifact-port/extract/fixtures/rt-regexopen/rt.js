// A runtime with an inner regex holding "})" and an inner local named data.
(function () { var close = /\}\)/g; var data = { queue: [] }; window.React = { version: "18", q: data }; })();
