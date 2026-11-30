//! The wallpaper service: forge-wallpaper's engine (library, set, next/prev,
//! favourites, colour from the wallpaper) behind the daemon's socket. The
//! work (decoding, palettes, thumbnails) runs on blocking threads, never on
//! the event loop, and each change is announced as WallpaperChanged. A
//! changed theme.json is picked up by settings.rs's watcher, which runs
//! forge-theme-sync as for any theme change.

use std::path::PathBuf;
use std::sync::Arc;

use forge_ipc::{Event, Reply, Request};

use crate::state::Hub;

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> Result<T, String> + Send + 'static) -> Result<T, String> {
    tokio::task::spawn_blocking(f).await.map_err(|e| e.to_string())?
}

fn announce(hub: &Hub, out: forge_wallpaper::Outcome) -> Reply {
    hub.emit(Event::WallpaperChanged { path: out.path.display().to_string(), palette: out.palette.clone() });
    Reply::Wallpaper(forge_ipc::WallpaperInfo { path: Some(out.path.display().to_string()), palette: out.palette })
}

/// A wallpaper request; None if `req` isn't one.
pub async fn handle(hub: &Arc<Hub>, req: Request) -> Option<Result<Reply, String>> {
    Some(match req {
        Request::WallpaperSet { target } => blocking(move || forge_wallpaper::set(&target)).await.map(|o| announce(hub, o)),
        Request::WallpaperNext => blocking(|| forge_wallpaper::step(1)).await.map(|o| announce(hub, o)),
        Request::WallpaperPrev => blocking(|| forge_wallpaper::step(-1)).await.map(|o| announce(hub, o)),
        Request::WallpaperCurrent => blocking(|| Ok(forge_wallpaper::info())).await.map(Reply::Wallpaper),
        Request::WallpaperFavourite { path, favourite } => {
            blocking(move || forge_wallpaper::favourite(&path, favourite)).await.map(|_| Reply::Ok)
        }
        Request::WallpaperPalette { path } => {
            blocking(move || forge_wallpaper::palette(&PathBuf::from(path))).await.map(Reply::Palette)
        }
        Request::WallpaperList { folder } => {
            let items = blocking(move || Ok(forge_wallpaper::list(folder.as_deref().map(std::path::Path::new)))).await;
            // Missing thumbnails are made afterwards, in the background.
            if let Ok(items) = &items {
                if items.iter().any(|i| i.thumbnail.is_none()) {
                    let items = items.clone();
                    tokio::task::spawn_blocking(move || forge_wallpaper::make_thumbnails(&items));
                }
            }
            items.map(Reply::Wallpapers)
        }
        Request::WallpaperSearch { source, query, anime, page } => {
            let q = forge_wallpaper::sources::Query { text: query, anime, page, at_least: None };
            blocking(move || forge_wallpaper::sources::search(&source, &q)).await.map(Reply::Online)
        }
        Request::WallpaperDownload { item } => {
            blocking(move || forge_wallpaper::sources::download(&item).map(|p| p.display().to_string())).await.map(Reply::Path)
        }
        _ => return None,
    })
}
