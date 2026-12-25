// forge-kwin's eyes and hands inside KWin. It pushes a snapshot after anything
// changes and asks the bridge for commands (a long poll: the call is held until
// there is one). @GEN@ is replaced on every load, so a stale poll is ignored.
"use strict";

const GEN = "@GEN@";
const NAME = "org.forgeos.KWin";
const PATH = "/org/forgeos/KWin";
// Tiled workspaces, master ratio, gap and window_rules; "layout" replaces it.
let layout = "@LAYOUT@";

function send(method) {
    const args = Array.prototype.slice.call(arguments, 1);
    callDBus.apply(null, [NAME, PATH, NAME, method].concat(args));
}

// Panels, docks and other layer surfaces come through as "normal" windows that
// skip the taskbar, can't be moved and sit on every desktop.
// A closed window stays in the stacking order while its animation plays.
function listed(w) {
    return w.managed && !w.deleted && !gone[id(w)] && (w.normalWindow || w.dialog) && !(w.skipTaskbar && !w.moveable && w.onAllDesktops);
}

const saved = {}; // id -> { edge, rect }: where a snapped window came from
const watched = {};
const gone = {};
const order = {}; // id -> when it was first seen: the oldest tile is master
const floating = {}; // id -> true: left alone on a tiled workspace
const untiled = {}; // id -> the rect a tiled window had before
let seen = 0;

function id(w) {
    return String(w.internalId);
}

function desktopIndex(w) {
    const d = w.desktops.length ? w.desktops[0] : workspace.currentDesktop;
    return workspace.desktops.indexOf(d) + 1;
}

function snapshot() {
    const windows = workspace.stackingOrder.filter(listed).map(function (w) {
        return {
            id: id(w),
            app: String(w.resourceClass),
            title: String(w.caption),
            desktop: desktopIndex(w),
            focused: workspace.activeWindow === w,
            minimized: w.minimized,
            maximized: w.maximizeMode === 3,
            fullscreen: w.fullScreen,
            snapped: saved[id(w)] ? saved[id(w)].edge : "",
        };
    });
    const screens = workspace.screens.map(function (o) {
        const g = o.geometry;
        return {
            name: String(o.name),
            make: String(o.manufacturer || ""),
            model: String(o.model || ""),
            x: g.x,
            y: g.y,
            width: Math.round(g.width * o.devicePixelRatio),
            height: Math.round(g.height * o.devicePixelRatio),
            scale: o.devicePixelRatio,
            primary: o === workspace.screenOrder[0],
        };
    });
    return {
        desktop: workspace.desktops.indexOf(workspace.currentDesktop) + 1,
        desktops: workspace.desktops.map(function (d) { return String(d.name); }),
        windows: windows,
        outputs: screens,
    };
}

function push() {
    send("Push", GEN, JSON.stringify(snapshot()));
}

// Many signals fire together; one push covers them.
const timer = new QTimer();
timer.singleShot = true;
timer.interval = 0;
timer.timeout.connect(function () {
    relayout();
    push();
});
function dirty() {
    timer.start();
}

function watch(w) {
    if (!listed(w) || watched[id(w)]) {
        return;
    }
    watched[id(w)] = true;
    order[id(w)] = ++seen;
    [w.captionChanged, w.desktopsChanged, w.minimizedChanged, w.fullScreenChanged, w.maximizedChanged,
        w.windowClassChanged, w.skipTaskbarChanged].forEach(function (s) { s.connect(dirty); });
    // A window the user drags or resizes is no longer snapped.
    w.moveResizedChanged.connect(function () {
        if (!(w.move || w.resize)) {
            return;
        }
        // Dragged out of the layout.
        if (layout.tiled.indexOf(desktopIndex(w)) >= 0) {
            floating[id(w)] = true;
        }
        delete saved[id(w)];
        dirty();
    });
}

// --- window_rules -------------------------------------------------------------

function ruleFor(w) {
    const app = String(w.resourceClass), title = String(w.caption);
    return layout.rules.find(function (r) {
        const appOk = r.app.endsWith("*") ? app.startsWith(r.app.slice(0, -1)) : r.app === "" || app === r.app;
        return appOk && (r.title === null || title.indexOf(r.title) >= 0);
    });
}

function place(w, rect) {
    const g = w.frameGeometry;
    if (g.x !== rect.x || g.y !== rect.y || g.width !== rect.width || g.height !== rect.height) {
        w.frameGeometry = rect;
    }
}

// For a window that has just appeared.
function applyRule(w) {
    const r = ruleFor(w);
    if (!r || !listed(w)) {
        return;
    }
    if (r.noDecorations) {
        w.noBorder = true;
    }
    if (r.float !== null) {
        floating[id(w)] = r.float;
    }
    if (r.workspace !== null && workspace.desktops.length) {
        w.desktops = [workspace.desktops[Math.min(Math.max(r.workspace, 1), workspace.desktops.length) - 1]];
    }
    if (r.size !== null || r.center) {
        const z = workspace.clientArea(KWin.MaximizeArea, w);
        const g = w.frameGeometry;
        // forge.toml's size is the window's own; the title bar comes on top.
        const width = r.size !== null ? r.size[0] : g.width;
        const height = r.size !== null ? r.size[1] + g.height - w.clientGeometry.height : g.height;
        place(w, {
            x: Math.round(z.x + Math.max(0, z.width - width) / 2),
            y: Math.round(z.y + Math.max(0, z.height - height) / 2),
            width: width,
            height: height,
        });
    }
}

// --- tiling -------------------------------------------------------------------

// Master and stack, as forge-comp lays them out, on each screen of its own.
function tileable(w, desktop) {
    return listed(w) && !floating[id(w)] && !w.minimized && !w.fullScreen && w.maximizeMode === 0 && !w.onAllDesktops
        && !w.dialog && !w.transient && w.resizeable && desktopIndex(w) === desktop;
}

function relayout() {
    layout.tiled.forEach(function (desktop) {
        workspace.screens.forEach(function (screen) {
            const tiles = workspace.stackingOrder.filter(function (w) {
                return tileable(w, desktop) && w.output === screen;
            }).sort(function (a, b) { return order[id(a)] - order[id(b)]; });
            const n = tiles.length;
            if (!n) {
                return;
            }
            const z = workspace.clientArea(KWin.MaximizeArea, tiles[0]);
            const g = layout.gap;
            const x = Math.round(z.x + g), y = Math.round(z.y + g);
            const fw = Math.round(z.width - 2 * g), fh = Math.round(z.height - 2 * g);
            const mw = Math.floor((fw - g) * layout.ratio);
            const sh = Math.floor((fh - g * (n - 2)) / (n - 1));
            tiles.forEach(function (w, i) {
                if (!untiled[id(w)]) {
                    const r = w.frameGeometry;
                    untiled[id(w)] = { x: r.x, y: r.y, width: r.width, height: r.height };
                }
                if (n === 1) {
                    place(w, { x: x, y: y, width: fw, height: fh });
                } else if (i === 0) {
                    place(w, { x: x, y: y, width: mw, height: fh });
                } else {
                    place(w, { x: x + mw + g, y: y + (i - 1) * (sh + g), width: fw - mw - g, height: sh });
                }
            });
        });
    });
}

function setLayout(next) {
    const before = layout.tiled;
    layout = next;
    workspace.stackingOrder.filter(listed).forEach(function (w) {
        const d = desktopIndex(w), was = before.indexOf(d) >= 0, is = layout.tiled.indexOf(d) >= 0;
        if (is && !was) {
            // Everything on it joins, snapped windows included.
            delete floating[id(w)];
            delete saved[id(w)];
        } else if (was && !is && untiled[id(w)]) {
            w.frameGeometry = untiled[id(w)];
            delete untiled[id(w)];
        }
    });
}

function find(wanted) {
    const all = workspace.stackingOrder;
    for (let i = 0; i < all.length; i++) {
        if (id(all[i]) === wanted) {
            return all[i];
        }
    }
    throw new Error("no such window");
}

function topWindow() {
    const all = workspace.stackingOrder;
    for (let i = all.length - 1; i >= 0; i--) {
        const w = all[i];
        if (listed(w) && !w.minimized && (w.onAllDesktops || w.desktops.indexOf(workspace.currentDesktop) >= 0)) {
            return w;
        }
    }
    return null;
}

function focus(w) {
    if (!w.onAllDesktops && w.desktops.length && w.desktops.indexOf(workspace.currentDesktop) < 0) {
        workspace.currentDesktop = w.desktops[0];
    }
    w.minimized = false;
    workspace.raiseWindow(w);
    workspace.activeWindow = w;
}

// The same halves and quarters forge-comp makes, gaps included.
function snapRect(w, edge, g) {
    const z = workspace.clientArea(KWin.MaximizeArea, w);
    const x = Math.round(z.x + g), y = Math.round(z.y + g);
    const fw = Math.round(z.width - 2 * g), fh = Math.round(z.height - 2 * g);
    const hw = Math.floor((fw - g) / 2), hh = Math.floor((fh - g) / 2);
    const rx = x + fw - hw, by = y + fh - hh;
    switch (edge) {
    case "left": return { x: x, y: y, width: hw, height: fh };
    case "right": return { x: rx, y: y, width: hw, height: fh };
    case "top-left": return { x: x, y: y, width: hw, height: hh };
    case "top-right": return { x: rx, y: y, width: hw, height: hh };
    case "bottom-left": return { x: x, y: by, width: hw, height: hh };
    case "bottom-right": return { x: rx, y: by, width: hw, height: hh };
    case "center": {
        const cw = Math.floor(fw * 2 / 3), ch = Math.floor(fh * 3 / 4);
        return { x: x + Math.floor((fw - cw) / 2), y: y + Math.floor((fh - ch) / 2), width: cw, height: ch };
    }
    }
    throw new Error("unknown edge " + edge);
}

function unsnap(w) {
    const s = saved[id(w)];
    if (s) {
        delete saved[id(w)];
        w.frameGeometry = s.rect;
    }
    return !!s;
}

function toggleMaximize(w) {
    unsnap(w);
    const on = w.maximizeMode !== 3;
    w.setMaximize(on, on);
}

function snap(w, edge, gap) {
    if (w.fullScreen) {
        w.fullScreen = false;
    }
    if (edge === "restore") {
        if (!unsnap(w) && w.maximizeMode !== 0) {
            w.setMaximize(false, false);
        }
    } else if (edge === "top") {
        if (w.maximizeMode !== 3) {
            toggleMaximize(w);
        }
    } else {
        if (w.maximizeMode !== 0) {
            w.setMaximize(false, false);
        }
        const g = w.frameGeometry;
        const before = saved[id(w)] ? saved[id(w)].rect : { x: g.x, y: g.y, width: g.width, height: g.height };
        saved[id(w)] = { edge: edge, rect: before };
        floating[id(w)] = true;
        w.frameGeometry = snapRect(w, edge, gap);
    }
}

function setDesktops(names) {
    while (workspace.desktops.length > names.length) {
        workspace.removeDesktop(workspace.desktops[workspace.desktops.length - 1]);
    }
    while (workspace.desktops.length < names.length) {
        workspace.createDesktop(workspace.desktops.length, names[workspace.desktops.length]);
    }
    workspace.desktops.forEach(function (d, i) { d.name = names[i]; });
}

function run(c) {
    switch (c.op) {
    case "switch":
        workspace.currentDesktop = workspace.desktops[c.workspace - 1];
        break;
    case "move": {
        const w = find(c.id);
        const d = workspace.desktops[c.workspace - 1];
        const wasActive = workspace.activeWindow === w;
        w.desktops = [d];
        if (wasActive && d !== workspace.currentDesktop) {
            const next = topWindow();
            if (next) {
                workspace.activeWindow = next;
            }
        }
        break;
    }
    case "focus": focus(find(c.id)); break;
    case "close": find(c.id).closeWindow(); break;
    case "minimize": {
        find(c.id).minimized = true;
        const next = topWindow();
        if (next) {
            workspace.activeWindow = next;
        }
        break;
    }
    case "maximize": toggleMaximize(find(c.id)); break;
    case "fullscreen": {
        const w = find(c.id);
        w.fullScreen = !w.fullScreen;
        break;
    }
    case "snap": snap(find(c.id), c.edge, c.gap); break;
    case "desktops": setDesktops(c.names); break;
    case "layout": setLayout(c.layout); break;
    default: throw new Error("unknown command " + c.op);
    }
}

function next() {
    send("NextCommand", GEN, function (text) {
        if (text === "stale") {
            return;
        }
        if (text !== "") {
            const c = JSON.parse(text);
            let error = "";
            try {
                run(c);
            } catch (e) {
                error = String(e.message || e);
            }
            timer.stop();
            relayout();
            push();
            send("Done", String(c.seq), error);
        }
        next();
    });
}

workspace.windowAdded.connect(function (w) {
    delete gone[id(w)];
    applyRule(w);
    watch(w);
    dirty();
});
workspace.windowRemoved.connect(function (w) {
    delete saved[id(w)];
    delete watched[id(w)];
    delete order[id(w)];
    delete floating[id(w)];
    delete untiled[id(w)];
    gone[id(w)] = true;
    dirty();
});
[workspace.windowActivated, workspace.currentDesktopChanged, workspace.desktopsChanged, workspace.screensChanged,
    workspace.screenOrderChanged].forEach(function (s) { s.connect(dirty); });
registerScreenEdge(KWin.ElectricTopLeft, function () { send("HotCorner"); });

workspace.stackingOrder.forEach(watch);
relayout();
push();
next();
