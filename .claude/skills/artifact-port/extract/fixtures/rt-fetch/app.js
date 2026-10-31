// The page's own code loads its data file and publishes it.
fetch("./data.json").then((r) => r.json()).then((d) => { window.DATA = d; });
