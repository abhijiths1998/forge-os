"""Forge Glass's base palette: the reference the other palettes copy.

Nothing runs this file. forge_ui (palette.dart), forge-comp (theme.rs),
Forge Browser's new tab page and Forge Terminal's "classic" scheme carry
these values; theme.json tints them at run time. It used to write KDE and
Konsole colour schemes, dropped with KDE.
"""

LIGHT = dict(
    name="Forge Glass Light",
    window=("#F3F2FA", "#EAE8F6"), window_fg="#1E2140", inactive_fg="#6E7391",
    view=("#FBFBFE", "#F3F2FA"), button=("#F7F6FC", "#EAE8F6"),
    header=("#EDEBF8", "#E4E1F4"), tooltip="#FBFBFE",
    selection="#6C7CF0", selection_fg="#FFFFFF",
    complementary=("#232640", "#2B2F4E"), complementary_fg="#E4E6F4",
    focus="#6C7CF0", hover="#8A9BF7",
    link="#5A6BE0", visited="#9A6BD8",
    negative="#D9576E", neutral="#D98A3E", positive="#3E9E6C",
    wm_active=("#EDEBF8", "#1E2140"), wm_inactive=("#F3F2FA", "#8A8EAA"),
    alpha=dict(window=105, header=95, view=145, tooltip=170, titlebar=100),
)

DARK = dict(
    name="Forge Glass Dark",
    window=("#1A1C33", "#20233D"), window_fg="#E4E6F4", inactive_fg="#9296B5",
    view=("#161830", "#1E2139"), button=("#262A47", "#2E3254"),
    header=("#1F2240", "#1A1C33"), tooltip="#20233D",
    selection="#7F8EF5", selection_fg="#FFFFFF",
    complementary=("#12142A", "#1A1C33"), complementary_fg="#E4E6F4",
    focus="#8A9BF7", hover="#A3B0FA",
    link="#9AAAFF", visited="#C3B7EE",
    negative="#F28B9B", neutral="#F6CFA8", positive="#8FD3A8",
    wm_active=("#1F2240", "#E4E6F4"), wm_inactive=("#1A1C33", "#7C80A0"),
    alpha=dict(window=105, header=95, view=145, tooltip=170, titlebar=100),
)


# Terminal: the same dark navy glass in both light and dark mode (Forge
# Terminal's "classic" palette).
KONSOLE = {
    "Background": "#232640", "Foreground": "#E4E6F4",
    "Color0": "#2E3254", "Color1": "#F28B9B", "Color2": "#8FD3A8", "Color3": "#F6CFA8",
    "Color4": "#8A9BF7", "Color5": "#C3B7EE", "Color6": "#9DBEF0", "Color7": "#D8DBEE",
    "Color0Intense": "#5A5F86", "Color1Intense": "#F7A9B6", "Color2Intense": "#A9E2BF",
    "Color3Intense": "#F9DDBF", "Color4Intense": "#A3B0FA", "Color5Intense": "#D6CDF5",
    "Color6Intense": "#B9D2F5", "Color7Intense": "#FFFFFF",
}
