//! How light the wallpaper is, place by place, for text drawn straight on it
//! with no glass between: the desktop's big clock (hearth-shell, told over
//! IPC) and the lock screen's. A coarse grid per screen, worked out once per
//! picture; sums only, so it can be tested.

use forge_ipc::ScreenBackdrop;
use smithay::desktop::layer_map_for_output;

use crate::state::Forge;

pub const COLS: usize = 64;
pub const ROWS: usize = 36;

#[cfg(test)]
/// Under this relative luminance light ink reads better than dark: where the
/// two Still Water inks have the same contrast. The shell's `lightInkFor`
/// (forge_widgets/ink.dart) uses the same figure.
pub const LIGHT_INK_BELOW: f32 = 0.22;

/// Each cell's relative luminance (linear, 0-255), row by row.
#[derive(Debug, PartialEq)]
pub struct Grid(pub Vec<u8>);

impl Grid {
    /// Of `w` x `h` RGBA pixels. Every third pixel each way is plenty.
    pub fn of(rgba: &[u8], w: usize, h: usize) -> Grid {
        let linear: [f32; 256] = std::array::from_fn(|i| crate::contrast::luminance([i as f32 / 255.0, 0.0, 0.0]) / 0.2126);
        let mut sum = vec![(0.0f32, 0u32); COLS * ROWS];
        if w > 0 && h > 0 && rgba.len() >= w * h * 4 {
            for y in (0..h).step_by(3.min(h.div_ceil(ROWS))) {
                for x in (0..w).step_by(3.min(w.div_ceil(COLS))) {
                    let p = &rgba[(y * w + x) * 4..];
                    let cell = &mut sum[y * ROWS / h * COLS + x * COLS / w];
                    cell.0 += 0.2126 * linear[p[0] as usize] + 0.7152 * linear[p[1] as usize] + 0.0722 * linear[p[2] as usize];
                    cell.1 += 1;
                }
            }
        }
        Grid(sum.into_iter().map(|(s, n)| if n == 0 { 0 } else { (s / n as f32 * 255.0).round() as u8 }).collect())
    }

    /// The mean under a rectangle given as fractions of the screen; None if
    /// it is empty or off it.
    pub fn mean(&self, x: f64, y: f64, w: f64, h: f64) -> Option<f32> {
        let span = |from: f64, len: f64, cells: usize| {
            let a = (from * cells as f64).floor().max(0.0) as usize;
            let b = ((from + len) * cells as f64).ceil().min(cells as f64).max(0.0) as usize;
            a..b
        };
        let (xs, ys) = (span(x, w, COLS), span(y, h, ROWS));
        let n = xs.len() * ys.len();
        (n > 0).then(|| ys.flat_map(|r| xs.clone().map(move |c| self.0[r * COLS + c] as f32)).sum::<f32>() / n as f32 / 255.0)
    }

    /// The cell a fifth of the way from the worst for that ink, under a
    /// rectangle: the brightest parts for light ink, the darkest for dark.
    pub fn worst(&self, x: f64, y: f64, w: f64, h: f64, light_ink: bool) -> Option<f32> {
        let span = |from: f64, len: f64, cells: usize| {
            let a = (from * cells as f64).floor().max(0.0) as usize;
            let b = ((from + len) * cells as f64).ceil().min(cells as f64).max(0.0) as usize;
            a..b
        };
        let (xs, ys) = (span(x, w, COLS), span(y, h, ROWS));
        let mut cells: Vec<u8> = ys.flat_map(|r| xs.clone().map(move |c| self.0[r * COLS + c])).collect();
        cells.sort_unstable();
        let at = cells.len().checked_sub(1)? * if light_ink { 4 } else { 1 } / 5;
        Some(cells[at] as f32 / 255.0)
    }

#[cfg(test)]
    pub fn wants_light_ink(&self, x: f64, y: f64, w: f64, h: f64) -> Option<bool> {
        self.mean(x, y, w, h).map(|l| l < LIGHT_INK_BELOW)
    }
}

impl Forge {
    /// Tells the subscribers when a screen's wallpaper or free area is not
    /// what they last heard. Once a frame; nothing changes without one.
    pub fn backdrop_update(&mut self) {
        let now = std::time::Instant::now();
        let screens: Vec<ScreenBackdrop> = self
            .space
            .outputs()
            .filter_map(|o| {
                let mode = o.current_mode()?;
                let size = mode.size.to_f64().to_logical(o.current_scale().fractional_scale()).to_i32_round::<i32>();
                let grid = self.wallpaper.grid((mode.size.w, mode.size.h), now)?;
                let free = layer_map_for_output(o).non_exclusive_zone();
                Some(ScreenBackdrop {
                    width: size.w,
                    height: size.h,
                    area: forge_ipc::Rect { x: free.loc.x, y: free.loc.y, w: free.size.w, h: free.size.h },
                    cols: COLS as u32,
                    rows: ROWS as u32,
                    luma: grid.0.clone(),
                })
            })
            .collect();
        if screens != self.wallpaper.told {
            self.wallpaper.told = screens.clone();
            self.ipc_event(forge_ipc::Event::Backdrop { screens });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn picture(w: usize, h: usize, f: impl Fn(usize, usize) -> [u8; 3]) -> Vec<u8> {
        (0..h).flat_map(|y| (0..w).map(move |x| (x, y))).flat_map(|(x, y)| {
            let [r, g, b] = f(x, y);
            [r, g, b, 255]
        }).collect()
    }

    #[test]
    fn black_wants_light_ink_and_white_dark() {
        let black = Grid::of(&picture(640, 360, |_, _| [0, 0, 0]), 640, 360);
        let white = Grid::of(&picture(640, 360, |_, _| [255, 255, 255]), 640, 360);
        assert_eq!(black.wants_light_ink(0.3, 0.1, 0.4, 0.2), Some(true));
        assert_eq!(white.wants_light_ink(0.3, 0.1, 0.4, 0.2), Some(false));
        assert_eq!(white.mean(0.0, 0.0, 1.0, 1.0), Some(1.0));
    }

    #[test]
    fn only_what_is_behind_counts() {
        // Light on top, dark below.
        let g = Grid::of(&picture(640, 360, |_, y| if y < 180 { [230, 235, 240] } else { [15, 20, 40] }), 640, 360);
        assert_eq!(g.wants_light_ink(0.2, 0.1, 0.6, 0.2), Some(false));
        assert_eq!(g.wants_light_ink(0.2, 0.7, 0.6, 0.2), Some(true));
    }

    #[test]
    fn small_odd_and_outside() {
        let g = Grid::of(&picture(5, 3, |_, _| [255, 255, 255]), 5, 3);
        assert_eq!(g.0.len(), COLS * ROWS);
        assert_eq!(g.mean(1.2, 0.0, 0.5, 0.5), None);
        assert_eq!(g.mean(0.5, 0.5, 0.0, 0.0), None);
        assert_eq!(Grid::of(&[], 0, 0).mean(0.0, 0.0, 1.0, 1.0), Some(0.0));
    }
}
