use super::*;

/// The sizes asked for: 1080p, 1280x800, and 1080p at 125 % and 200 %,
/// plus what is smaller than any of them.
const SIZES: [(f64, f64); 6] = [(1920.0, 1080.0), (1280.0, 800.0), (1536.0, 864.0), (960.0, 540.0), (1280.0, 720.0), (2560.0, 1440.0)];

fn login(people: usize) -> View {
    View {
        field: Some(Field { shapes: (0..40).collect(), visible: None, placeholder: "Password".into() }),
        line: Some("Wrong password".into()),
        chip: "US · 82 %".into(),
        login: Some(Login {
            people: (0..people).map(|i| format!("Person {i}")).collect(),
            sessions: vec!["Desktop".into(), "Steam".into()],
            power: ["Sleep".into(), "Restart".into(), "Shut down".into()],
            ..Default::default()
        }),
        ..Default::default()
    }
}

fn overlap(a: Rect, b: Rect) -> bool {
    a.x < b.x + b.w - 0.5 && b.x < a.x + a.w - 0.5 && a.y < b.y + b.h - 0.5 && b.y < a.y + a.h - 0.5
}

#[test]
fn the_clock_is_where_the_desktop_has_it() {
    for size in SIZES {
        let r = clock_rect(size);
        assert_eq!((r.y, r.w, r.h), (149.0, 760.0, 200.0), "{size:?}");
        assert!((r.x + r.w / 2.0 - size.0 / 2.0).abs() <= 0.5);
    }
}

#[test]
fn nothing_overlaps_or_leaves_the_screen() {
    for size in SIZES {
        for people in [1, 2, 9] {
            let mut view = login(people);
            view.size = size;
            view.login.as_mut().unwrap().person = people - 1;
            view.login.as_mut().unwrap().person_at = (people - 1) as f64;
            let scene = scene(&view, &|_| true);
            let glass: Vec<Rect> = scene.items.iter().filter(|i| matches!(i, Item::Glass { .. })).map(Item::at).collect();
            for (i, a) in glass.iter().enumerate() {
                assert!(a.x >= -0.5 && a.y >= -0.5 && a.x + a.w <= size.0 + 0.5 && a.y + a.h <= size.1 + 0.5, "{size:?} {people}: {a:?} off screen");
                for b in &glass[i + 1..] {
                    assert!(!overlap(*a, *b), "{size:?} {people}: {a:?} over {b:?}");
                }
            }
            // The date ends 184 below the clock's top: nothing of glass above it.
            assert!(glass.iter().all(|r| r.y >= 149.0 + 184.0), "{size:?}: under the clock {glass:?}");
            // Every choice can be clicked, the chosen person among them.
            for hit in [Hit::Go, Hit::Power(0), Hit::Power(2), Hit::Session(1)] {
                assert!(scene.hits.iter().any(|h| h.1 == hit), "{size:?}: no {hit:?}");
            }
            assert_eq!(people > 1, scene.hits.iter().any(|h| h.1 == Hit::Person(people - 1)));
            for (r, hit) in &scene.hits {
                if !matches!(hit, Hit::Field) {
                    assert_eq!(scene.hit(r.x + r.w / 2.0, r.y + r.h / 2.0), Some(*hit), "{size:?}");
                }
            }
        }
    }
}

#[test]
fn at_rest_there_is_the_clock_and_no_field() {
    let view = View { chip: "US".into(), ..Default::default() };
    let scene = scene(&view, &|_| true);
    assert!(scene.hits.is_empty());
    assert!(scene.items.iter().any(|i| matches!(i, Item::Art { art: Art::Clock { .. }, .. })));
    assert!(matches!(scene.items.last(), Some(Item::Art { art: Art::Veil { .. }, .. })), "the veil is behind all");
}

#[test]
fn the_highlight_glides_between_rows() {
    let at = |session_at: f64| {
        let mut view = login(1);
        view.login.as_mut().unwrap().session_at = session_at;
        let scene = scene(&view, &|_| true);
        scene.items.iter().filter_map(|i| match i {
            Item::Art { art: Art::Fill { ink: [255, 255, 255, 51], .. }, at } => Some(*at),
            _ => None,
        }).next().expect("a highlight")
    };
    let (a, mid, b) = (at(0.0), at(0.5), at(1.0));
    assert!(a.x < mid.x && mid.x < b.x);
}

#[test]
fn a_bright_wallpaper_turns_the_clock_dark() {
    let view = View::default();
    for light in [true, false] {
        let scene = scene(&view, &|_| light);
        assert!(scene.items.iter().any(|i| matches!(i, Item::Art { art: Art::Clock { light: l, .. }, .. } if *l == light)));
    }
}

#[test]
fn every_piece_draws_at_any_scale() {
    for s in [1.0, 1.25, 2.0] {
        for dark in [true, false] {
            let mut view = login(3);
            view.dark = dark;
            view.minute = 29_000_000;
            view.login.as_mut().unwrap().focus = Some(Hit::Power(1));
            for item in scene(&view, &|_| dark).items {
                if let Item::Art { art, at } = item {
                    let pixmap = paint_art(&art, (at.w, at.h), s).expect("drawn");
                    if !matches!(art, Art::Veil { .. }) {
                        assert!(pixmap.data().iter().any(|b| *b != 0), "{art:?} is empty at {s}");
                    }
                }
            }
        }
    }
}

#[test]
fn a_heavier_weight_is_wider() {
    // Only with a variable font; a static one has one width.
    let (light, heavy) = (text_width("Password", 20.0, 300), text_width("Password", 20.0, 700));
    assert!(light > 0.0 && heavy >= light);
}
