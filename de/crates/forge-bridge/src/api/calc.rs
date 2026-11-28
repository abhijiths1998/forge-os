//! The launcher's calculator: "2+2", "sqrt(2)*3", "15% of 80".

use flutter_rust_bridge::frb;

#[frb(sync)]
pub fn calculate(expr: String) -> Option<String> {
    let e = expr.trim().trim_start_matches('=');
    if e.is_empty() || !e.chars().any(|c| c.is_ascii_digit()) {
        return None;
    }
    // "x% of y"
    if let Some((p, of)) = e.split_once("% of ") {
        let (p, of): (f64, f64) = (p.trim().parse().ok()?, of.trim().parse().ok()?);
        return Some(fmt(p / 100.0 * of));
    }
    let e = e.replace('×', "*").replace('÷', "/");
    let n = meval::eval_str(&e).ok()?;
    // A bare number isn't a calculation.
    if e.trim().parse::<f64>().is_ok() {
        return None;
    }
    Some(fmt(n))
}

fn fmt(n: f64) -> String {
    if !n.is_finite() {
        return "∞".into();
    }
    if n.fract() == 0.0 && n.abs() < 1e15 {
        return format!("{}", n as i64);
    }
    let s = format!("{:.10}", n);
    s.trim_end_matches('0').trim_end_matches('.').to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sums() {
        assert_eq!(calculate("2+2".into()).as_deref(), Some("4"));
        assert_eq!(calculate("1/4".into()).as_deref(), Some("0.25"));
        assert_eq!(calculate("15% of 80".into()).as_deref(), Some("12"));
        assert_eq!(calculate("firefox".into()), None);
        assert_eq!(calculate("42".into()), None);
    }
}
