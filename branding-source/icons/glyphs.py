"""The drawings, on Lucide's 24-unit grid. They are drawn in a group that has
a white round stroke and no fill; an element says otherwise itself.

A "<name>-small" drawing, if there is one, is used at 16 and 24 px.

App glyphs: Lucide (https://lucide.dev), ISC licence, see LICENSE.lucide.
Game pictures: drawn here.
"""

GLYPHS = {
    "folder": '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
    "compass": '<circle cx="12" cy="12" r="10"/><path d="m16.24 7.76-1.804 5.411a2 2 0 0 1-1.265 1.265L7.76 16.24l1.804-5.411a2 2 0 0 1 1.265-1.265z"/>',
    "terminal": '<path d="M12 19h8"/><path d="m4 17 6-6-6-6"/>',
    "braces": '<path d="M8 3H7a2 2 0 0 0-2 2v5a2 2 0 0 1-2 2 2 2 0 0 1 2 2v5c0 1.1.9 2 2 2h1"/><path d="M16 21h1a2 2 0 0 0 2-2v-5c0-1.1.9-2 2-2a2 2 0 0 1-2-2V5a2 2 0 0 0-2-2h-1"/>',
    "music-2": '<path d="m19 6-5.2-3.9a.5.5 0 0 0-.8.4V18"/><circle cx="9" cy="18" r="4"/>',
    "notebook-pen": '<path d="M13.4 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-7.4"/><path d="M2 6h4"/><path d="M2 10h4"/><path d="M2 14h4"/><path d="M2 18h4"/><path d="M21.378 5.626a1 1 0 1 0-3.004-3.004l-5.01 5.012a2 2 0 0 0-.506.854l-.837 2.87a.5.5 0 0 0 .62.62l2.87-.837a2 2 0 0 0 .854-.506z"/>',
    "gamepad-2": '<line x1="6" x2="10" y1="11" y2="11"/><line x1="8" x2="8" y1="9" y2="13"/><line x1="15" x2="15.01" y1="12" y2="12"/><line x1="18" x2="18.01" y1="10" y2="10"/><path d="M17.32 5H6.68a4 4 0 0 0-3.978 3.59l-.017.152C2.604 9.416 2 14.456 2 16a3 3 0 0 0 3 3c1 0 1.5-.5 2-1l1.414-1.414A2 2 0 0 1 9.828 16h4.344a2 2 0 0 1 1.414.586L17 18c.5.5 1 1 2 1a3 3 0 0 0 3-3c0-1.545-.604-6.584-.685-7.258q-.01-.075-.017-.151A4 4 0 0 0 17.32 5"/>',
    "shopping-bag": '<path d="M16 10a4 4 0 0 1-8 0"/><path d="M3.103 6.034h17.794"/><path d="M3.4 5.467a2 2 0 0 0-.4 1.2V20a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2V6.667a2 2 0 0 0-.4-1.2l-2-2.667A2 2 0 0 0 17 2H7a2 2 0 0 0-1.6.8z"/>',
    "sliders-horizontal": '<path d="M10 5H3"/><path d="M12 19H3"/><path d="M14 3v4"/><path d="M16 17v4"/><path d="M21 12h-9"/><path d="M21 19h-5"/><path d="M21 5h-7"/><path d="M8 10v4"/><path d="M8 12H3"/>',
    "calendar-days": '<path d="M8 2v3"/><path d="M16 2v3"/><rect x="3" y="3" width="18" height="18" rx="2"/><path d="M3 9h18"/><path d="M8 13h.01"/><path d="M12 13h.01"/><path d="M16 13h.01"/><path d="M8 17h.01"/><path d="M12 17h.01"/><path d="M16 17h.01"/>',
    "thermometer": '<path d="M14 4v10.54a4 4 0 1 1-4 0V4a2 2 0 0 1 4 0"/>',
    "palette": '<path d="M12 22a1 1 0 0 1 0-20 10 9 0 0 1 10 9 5 5 0 0 1-5 5h-2.25a1.75 1.75 0 0 0-1.4 2.8l.3.4a1.75 1.75 0 0 1-1.4 2.8z"/><circle cx="13.5" cy="6.5" r=".5" fill="#ffffff"/><circle cx="17.5" cy="10.5" r=".5" fill="#ffffff"/><circle cx="6.5" cy="12.5" r=".5" fill="#ffffff"/><circle cx="8.5" cy="7.5" r=".5" fill="#ffffff"/>',
    "image": '<rect width="18" height="18" x="3" y="3" rx="2" ry="2"/><circle cx="9" cy="9" r="2"/><path d="m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21"/>',
    "camera": '<path d="M13.997 4a2 2 0 0 1 1.76 1.05l.486.9A2 2 0 0 0 18.003 7H20a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2h1.997a2 2 0 0 0 1.759-1.048l.489-.904A2 2 0 0 1 10.004 4z"/><circle cx="12" cy="13" r="3"/>',
    "sparkles": '<path d="M11.017 2.814a1 1 0 0 1 1.966 0l1.051 5.558a2 2 0 0 0 1.594 1.594l5.558 1.051a1 1 0 0 1 0 1.966l-5.558 1.051a2 2 0 0 0-1.594 1.594l-1.051 5.558a1 1 0 0 1-1.966 0l-1.051-5.558a2 2 0 0 0-1.594-1.594l-5.558-1.051a1 1 0 0 1 0-1.966l5.558-1.051a2 2 0 0 0 1.594-1.594z"/><path d="M20 2v4"/><path d="M22 4h-4"/><circle cx="4" cy="20" r="2"/>',
    "search": '<path d="m21 21-4.34-4.34"/><circle cx="11" cy="11" r="8"/>',
    "joystick": '<rect width="18" height="6" x="3" y="15" rx="2"/><path d="M6 15v-2"/><path d="M12 15V9"/><circle cx="12" cy="6" r="3"/>',
    "command": '<path d="M15 6v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3V6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3"/>',
    "file-text": '<path d="M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z"/><path d="M14 2v5a1 1 0 0 0 1 1h5"/><path d="M10 9H8"/><path d="M16 13H8"/><path d="M16 17H8"/>',
    "file-code": '<path d="M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z"/><path d="M14 2v5a1 1 0 0 0 1 1h5"/><path d="M10 12.5 8 15l2 2.5"/><path d="m14 12.5 2 2.5-2 2.5"/>',
    # --- the games ---
    # Bramble Bound: the fox's face.
    "fox": '<path d="M3 3l5 4h8l5-4v9l-9 9-9-9z"/><path d="M8.5 12h.01M15.5 12h.01"/><path d="M10.5 17.2 12 18.5l1.5-1.3z" fill="#ffffff"/>',
    # Hardlight: a sight on a lit core.
    "sight": '<circle cx="12" cy="12" r="7"/><path d="M12 1.5v6M12 16.5v6M1.5 12h6M16.5 12h6"/><circle cx="12" cy="12" r="1.6" fill="#ffffff"/>',
    # Lumen Drift: a drifting light and its wake.
    "lumen": '<circle cx="15" cy="9" r="3.6" fill="#ffffff"/><circle cx="15" cy="9" r="7" stroke-opacity="0.55"/><path d="M9.5 14.5 3 21M6 14l-3 3M10 18l-3 3"/>',
    # Orbit Golf: the flag on a ringed planet.
    "orbit": '<circle cx="11" cy="15" r="6"/><ellipse cx="11" cy="15" rx="10" ry="3" transform="rotate(-18 11 15)" stroke-opacity="0.6"/><path d="M13 9.3V2l7 2.6L13 7.4" />',
    # Port Calder: the bridge tower and its cables.
    "bridge": '<path d="M8 21V3M16 21V3M8 7h8M8 12h8"/><path d="M2 14c3-1 5-5 6-11M22 14c-3-1-5-5-6-11M2 17h20"/>',
    # Prism Smash: bricks, the ball and the paddle.
    "bricks": '<rect x="2" y="3" width="6" height="4" rx="1" fill="#ffffff"/><rect x="9" y="3" width="6" height="4" rx="1"/><rect x="16" y="3" width="6" height="4" rx="1" fill="#ffffff"/><rect x="5.5" y="9" width="6" height="4" rx="1"/><circle cx="14.5" cy="15" r="2" fill="#ffffff"/><path d="M7 21h10"/>',
    # Deep Delve: the Hollow Star at the bottom of the stairs.
    "delve": '<path d="M2 4h5v5h5v5h5"/><path d="m17.5 14.5 1.2 2.6 2.8.4-2 2 .5 2.8-2.5-1.4-2.5 1.4.5-2.8-2-2 2.8-.4z"/>',
    # Ember Isle: a beacon alight on its island.
    "beacon": '<path d="M12 2q.6 2 2.2 3.4T15.500 8a3.500 3.500 0 0 1-7 0c0-1 .4-1.8 1-2.400.2 1 .8 1.400 1.4 1.400C10.900 5.500 10.500 4 12 2z" fill="#ffffff"/><path d="m10 13.500-2 5.500M14 13.500l2 5.500M10.500 13.500h3"/><path d="M2 21q2.500-2 5 0t5 0 5 0 5 0"/>',
    # Nova Lancer: the fighter.
    "lancer": '<path d="M12 2l3 8 6 7v3l-6-2-3 3-3-3-6 2v-3l6-7z"/><path d="M12 9v5"/><path d="M5 4h.01M19 5h.01M20 10h.01M4 10h.01"/>',
    # Relic Runner: the Sunstone.
    "sunstone": '<path d="M8.5 9h7l2.5 3.5-6 8.5-6-8.5z"/><path d="M6 12.5h12"/><path d="M12 2v3.5M5 4.500l2.200 2.500M19 4.500l-2.200 2.500"/>',
    # Tongs: two long reins on one rivet, the jaws closing on a clipping.
    "tongs": '<path d="M4.500 22.500 14 11.500c3-1 4-3.500 4-6.500l-3.500-.500"/><path d="M19.500 22.500 10 11.500c-3-1-4-3.500-4-6.500l3.500-.500"/><rect x="9.500" y="2" width="5" height="5" rx="0.500"/><circle cx="12" cy="13.800" r="1.400" fill="#ffffff"/>',
    "mettle": '<path d="M12 2.5 20.3 7.25v9.500L12 21.500 3.700 16.750v-9.500z"/><path d="M12 7.5l1.3 3.200 3.200 1.300-3.200 1.300-1.3 3.200-1.3-3.200-3.200-1.300 3.200-1.3z" fill="#ffffff"/>',
    "tongs-small": '<path d="M4.500 22.500 14 11.500c3-1 4-3.500 4-8l-3.500-1.500"/><path d="M19.500 22.500 10 11.500c-3-1-4-3.500-4-8L9.500 2"/>',
    # Bellows: a forge bellows from the side, blowing (for the voice).
    "bellows": '<path d="M18 10.300 10 5.200C5.500 3 2.500 7 2.500 12s3 9 7.500 6.800l8-5.100z"/><path d="M4 7 1 3.500M4 17l-3 3.500" stroke-width="2.600"/><path d="M8.500 8v8M12.500 9.500v5"/><path d="M18 12h2.500" stroke-width="2.800"/><path d="M22.500 8.500q1.500 3.500 0 7"/>',
    "bellows-small": '<path d="M17.500 10 10 4.800C5 2.500 2.500 7 2.500 12s2.500 9.500 7.500 7.200l7.500-5.200z"/><path d="M4 7 1 3M4 17l-3 4"/><path d="M17.500 12H22" stroke-width="3"/>',
    # Striker: a fire steel and the spark it throws.
    "striker": '<path d="m2 17 5-5 7 1.500 2 5.500-4.500 3H5z"/><path d="M3.500 8 10 1.500" stroke-width="3.2"/><path d="m17 3 1.400 4.600L23 9l-4.600 1.400L17 15l-1.400-4.600L11 9l4.600-1.400z" fill="#ffffff"/>',
    # Diecast: a web page's globe pressed in a mould.
    "diecast": '<path d="M2 9v10a3 3 0 0 0 3 3h14a3 3 0 0 0 3-3V9"/><circle cx="12" cy="9.5" r="7.5"/><path d="M4.5 9.5h15M12 2c-4 4-4 11 0 15M12 2c4 4 4 11 0 15"/>',
    # Weld: a screen and a phone joined by a seam.
    "weld": '<path d="M10 14H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11a2 2 0 0 1 2 2v2"/><path d="M6 18h4M8 14v4"/><rect x="14" y="10" width="8" height="12" rx="2"/><path d="M10 14l1.300-2 1.400 3 1.300-2" stroke-width="2.4"/>',
    # Smelter: a crucible tipped, pouring.
    "smelter": '<g transform="rotate(40 9.500 8.500)"><path d="M1.500 4h16"/><path d="M3.500 4.500l1.700 7.800a2.500 2.500 0 0 0 2.400 2h3.800a2.500 2.500 0 0 0 2.400-2l1.700-7.800z" fill="#ffffff"/></g><path d="M17 14q2 1.500 1.800 4.500" stroke-width="2.6"/><path d="M12 19.500h11l-1.500 3h-8z" fill="#ffffff"/>',
    # Foundry and its three: the F, a sheet's cells, a slide playing, a T.
    "foundry": '<path d="M7 20.500V3.500h11.500M7 11.500h9.500"/>',
    "lattice": '<rect x="3" y="4" width="18" height="16" rx="1.500"/><path d="M3 9.500h18M3 14.800h18M9.500 4v16"/>',
    "showpiece": '<rect x="3" y="3.500" width="18" height="13" rx="1.500"/><path d="M12 16.500v4M8 20.500h8M10 7.500 15 10l-5 2.500z"/>',
    "typecast": '<path d="M5 5h14M12 5v14M9 19h6"/>',
}
