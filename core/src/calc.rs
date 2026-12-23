/// Pure-Rust calculator & unit conversion engine for instant launcher evaluation.

#[derive(Debug, Clone)]
pub struct CalcResult {
    pub expression: String,
    pub formatted: String,
    pub raw: f64,
}

pub fn evaluate(input: &str) -> Option<CalcResult> {
    let trimmed = input.trim();
    if trimmed.len() < 2 {
        return None;
    }

    // 1. Try unit conversion: "<expr> <unit> to|in <unit>"
    if let Some(res) = try_unit_conversion(trimmed) {
        return Some(res);
    }

    // 2. Try percentage phrasing: "<num>% of <expr>"
    if let Some(res) = try_percent_of(trimmed) {
        return Some(res);
    }

    // 3. Standard math expression: must contain an operator, parens, hex/bin prefix, or known function
    // so typing a plain number like "2026" doesn't spam the calculator card.
    if !looks_like_math(trimmed) {
        return None;
    }

    let val = eval_math(trimmed)?;
    if !val.is_finite() {
        return None;
    }

    Some(CalcResult {
        expression: trimmed.to_string(),
        formatted: format_number(val),
        raw: val,
    })
}

fn looks_like_math(s: &str) -> bool {
    let lower = s.to_ascii_lowercase();
    if lower.starts_with("0x") || lower.starts_with("0b") {
        return true;
    }
    let has_op = s
        .bytes()
        .any(|b| matches!(b, b'+' | b'-' | b'*' | b'/' | b'^' | b'%' | b'('));
    if !has_op {
        return false;
    }
    // Reject paths like "/Applications/Safari" or flags like "--help"
    if s.starts_with('/') || s.starts_with("--") {
        return false;
    }
    // Must contain at least one digit or pi/e constant with an operator
    s.bytes().any(|b| b.is_ascii_digit()) || lower.contains("pi")
}

fn try_percent_of(s: &str) -> Option<CalcResult> {
    let lower = s.to_ascii_lowercase();
    let idx = lower.find("% of ")?;
    let lhs = s[..idx].trim();
    let rhs = s[idx + 5..].trim();
    let p = eval_math(lhs)?;
    let base = eval_math(rhs)?;
    let val = (p / 100.0) * base;
    if !val.is_finite() {
        return None;
    }
    Some(CalcResult {
        expression: s.to_string(),
        formatted: format_number(val),
        raw: val,
    })
}

fn try_unit_conversion(s: &str) -> Option<CalcResult> {
    let lower = s.to_ascii_lowercase();
    let (lhs, to_unit) = if let Some(i) = lower.rfind(" to ") {
        (s[..i].trim(), lower[i + 4..].trim())
    } else if let Some(i) = lower.rfind(" in ") {
        (s[..i].trim(), lower[i + 4..].trim())
    } else {
        return None;
    };

    if lhs.is_empty() || to_unit.is_empty() {
        return None;
    }

    // Split lhs into numeric expression + from_unit (e.g. "72 f", "100km", "5.5 gb")
    let split_pos = lhs
        .char_indices()
        .rev()
        .take_while(|&(_, c)| c.is_ascii_alphabetic() || c == '°')
        .last()
        .map(|(i, _)| i)?;

    let num_part = lhs[..split_pos].trim();
    let from_unit = lhs[split_pos..].trim().to_ascii_lowercase();
    if num_part.is_empty() || from_unit.is_empty() {
        return None;
    }

    let val = eval_math(num_part)?;
    let (converted, unit_label) = convert_units(val, &from_unit, to_unit)?;
    Some(CalcResult {
        expression: s.to_string(),
        formatted: format!("{} {}", format_number(converted), unit_label),
        raw: converted,
    })
}

fn convert_units(val: f64, from: &str, to: &str) -> Option<(f64, &'static str)> {
    // Temperature
    let temp = |u: &str| match u {
        "c" | "°c" | "celsius" => Some('c'),
        "f" | "°f" | "fahrenheit" => Some('f'),
        "k" | "kelvin" => Some('k'),
        _ => None,
    };
    if let (Some(fc), Some(tc)) = (temp(from), temp(to)) {
        let c = match fc {
            'c' => val,
            'f' => (val - 32.0) * 5.0 / 9.0,
            'k' => val - 273.15,
            _ => unreachable!(),
        };
        let (out, label) = match tc {
            'c' => (c, "°C"),
            'f' => (c * 9.0 / 5.0 + 32.0, "°F"),
            'k' => (c + 273.15, "K"),
            _ => unreachable!(),
        };
        return Some((out, label));
    }

    // Linear factor tables (factor to base unit, display suffix)
    type Table = &'static [(&'static [&'static str], f64, &'static str)];

    const LENGTH: Table = &[
        (&["mm", "millimeter", "millimeters"], 0.001, "mm"),
        (&["cm", "centimeter", "centimeters"], 0.01, "cm"),
        (&["m", "meter", "meters"], 1.0, "m"),
        (&["km", "kilometer", "kilometers"], 1000.0, "km"),
        (&["in", "inch", "inches"], 0.0254, "in"),
        (&["ft", "foot", "feet"], 0.3048, "ft"),
        (&["yd", "yard", "yards"], 0.9144, "yd"),
        (&["mi", "mile", "miles"], 1609.344, "mi"),
    ];

    const MASS: Table = &[
        (&["mg", "milligram", "milligrams"], 0.001, "mg"),
        (&["g", "gram", "grams"], 1.0, "g"),
        (&["kg", "kilogram", "kilograms"], 1000.0, "kg"),
        (&["oz", "ounce", "ounces"], 28.349523125, "oz"),
        (&["lb", "lbs", "pound", "pounds"], 453.59237, "lb"),
    ];

    const DATA: Table = &[
        (&["b", "byte", "bytes"], 1.0, "B"),
        (&["kb", "kilobyte", "kilobytes"], 1_000.0, "KB"),
        (&["mb", "megabyte", "megabytes"], 1_000_000.0, "MB"),
        (&["gb", "gigabyte", "gigabytes"], 1_000_000_000.0, "GB"),
        (&["tb", "terabyte", "terabytes"], 1_000_000_000_000.0, "TB"),
        (&["kib"], 1024.0, "KiB"),
        (&["mib"], 1_048_576.0, "MiB"),
        (&["gib"], 1_073_741_824.0, "GiB"),
        (&["tib"], 1_099_511_627_776.0, "TiB"),
    ];

    const TIME: Table = &[
        (&["ms", "millisecond", "milliseconds"], 0.001, "ms"),
        (&["s", "sec", "second", "seconds"], 1.0, "s"),
        (&["min", "mins", "minute", "minutes"], 60.0, "min"),
        (&["h", "hr", "hrs", "hour", "hours"], 3600.0, "hr"),
        (&["d", "day", "days"], 86400.0, "d"),
        (&["wk", "week", "weeks"], 604800.0, "wk"),
    ];

    for table in [LENGTH, MASS, DATA, TIME] {
        let f_entry = table.iter().find(|(names, _, _)| names.contains(&from));
        let t_entry = table.iter().find(|(names, _, _)| names.contains(&to));
        if let (Some(&(_, ff, _)), Some(&(_, tf, label))) = (f_entry, t_entry) {
            return Some((val * ff / tf, label));
        }
    }

    None
}

pub fn format_number(v: f64) -> String {
    if v == 0.0 {
        return "0".to_string();
    }
    let rounded = v.round();
    if (v - rounded).abs() < 1e-10 && v.abs() < 1e15 {
        return format!("{}", rounded as i64);
    }
    if v.abs() >= 1e12 || (v.abs() > 0.0 && v.abs() < 1e-6) {
        return format!("{v:.6e}");
    }
    let s = format!("{v:.8}");
    s.trim_end_matches('0').trim_end_matches('.').to_string()
}

/* -------------------- Recursive-Descent Math Parser -------------------- */

#[derive(Debug, Clone, PartialEq)]
enum Tok {
    Num(f64),
    Ident(String),
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Caret,
    LParen,
    RParen,
    Comma,
}

fn tokenize(input: &str) -> Option<Vec<Tok>> {
    let bytes = input.as_bytes();
    let mut i = 0;
    let mut toks = Vec::new();
    while i < bytes.len() {
        let b = bytes[i];
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        match b {
            b'+' => { toks.push(Tok::Plus); i += 1; }
            b'-' => { toks.push(Tok::Minus); i += 1; }
            b'*' | b'x' if b == b'*' => { toks.push(Tok::Star); i += 1; }
            b'/' => { toks.push(Tok::Slash); i += 1; }
            b'%' => { toks.push(Tok::Percent); i += 1; }
            b'^' => { toks.push(Tok::Caret); i += 1; }
            b'(' => { toks.push(Tok::LParen); i += 1; }
            b')' => { toks.push(Tok::RParen); i += 1; }
            b',' => { toks.push(Tok::Comma); i += 1; }
            b'0' if i + 2 <= bytes.len() && (bytes[i + 1] == b'x' || bytes[i + 1] == b'X') => {
                let start = i + 2;
                let mut end = start;
                while end < bytes.len() && bytes[end].is_ascii_hexdigit() {
                    end += 1;
                }
                if end == start { return None; }
                let v = i64::from_str_radix(&input[start..end], 16).ok()?;
                toks.push(Tok::Num(v as f64));
                i = end;
            }
            b'0' if i + 2 <= bytes.len() && (bytes[i + 1] == b'b' || bytes[i + 1] == b'B') => {
                let start = i + 2;
                let mut end = start;
                while end < bytes.len() && (bytes[end] == b'0' || bytes[end] == b'1') {
                    end += 1;
                }
                if end == start { return None; }
                let v = i64::from_str_radix(&input[start..end], 2).ok()?;
                toks.push(Tok::Num(v as f64));
                i = end;
            }
            b'0'..=b'9' | b'.' => {
                let start = i;
                let mut has_dot = false;
                while i < bytes.len() {
                    if bytes[i].is_ascii_digit() || bytes[i] == b'_' {
                        i += 1;
                    } else if bytes[i] == b'.' && !has_dot {
                        has_dot = true;
                        i += 1;
                    } else {
                        break;
                    }
                }
                let cleaned = input[start..i].replace('_', "");
                let v: f64 = cleaned.parse().ok()?;
                toks.push(Tok::Num(v));
            }
            b'a'..=b'z' | b'A'..=b'Z' => {
                let start = i;
                while i < bytes.len() && bytes[i].is_ascii_alphanumeric() {
                    i += 1;
                }
                toks.push(Tok::Ident(input[start..i].to_ascii_lowercase()));
            }
            _ => return None,
        }
    }
    Some(toks)
}

struct Parser {
    toks: Vec<Tok>,
    pos: usize,
    depth: usize,
}

const MAX_PARSE_DEPTH: usize = 64;

impl Parser {
    fn peek(&self) -> Option<&Tok> {
        self.toks.get(self.pos)
    }

    fn next(&mut self) -> Option<Tok> {
        let t = self.toks.get(self.pos).cloned()?;
        self.pos += 1;
        Some(t)
    }

    fn parse_expr(&mut self) -> Option<f64> {
        if self.depth >= MAX_PARSE_DEPTH {
            return None;
        }
        self.depth += 1;
        let res = self.parse_expr_inner();
        self.depth -= 1;
        res
    }

    fn parse_expr_inner(&mut self) -> Option<f64> {
        let mut lhs = self.parse_term(true)?;
        while let Some(t) = self.peek() {
            match t {
                Tok::Plus => {
                    self.next();
                    let rhs = self.parse_term(false)?;
                    if matches!(self.peek(), Some(Tok::Percent)) {
                        self.next();
                        lhs += lhs * (rhs / 100.0);
                    } else {
                        lhs += rhs;
                    }
                }
                Tok::Minus => {
                    self.next();
                    let rhs = self.parse_term(false)?;
                    if matches!(self.peek(), Some(Tok::Percent)) {
                        self.next();
                        lhs -= lhs * (rhs / 100.0);
                    } else {
                        lhs -= rhs;
                    }
                }
                _ => break,
            }
        }
        Some(lhs)
    }

    fn parse_term(&mut self, allow_trailing_pct: bool) -> Option<f64> {
        let mut lhs = self.parse_power()?;
        while let Some(t) = self.peek() {
            match t {
                Tok::Star => {
                    self.next();
                    lhs *= self.parse_power()?;
                }
                Tok::Slash => {
                    self.next();
                    let r = self.parse_power()?;
                    if r == 0.0 { return None; }
                    lhs /= r;
                }
                Tok::Percent => {
                    let next_tok = self.toks.get(self.pos + 1);
                    if matches!(next_tok, Some(Tok::Num(_) | Tok::LParen | Tok::Ident(_))) {
                        self.next();
                        let r = self.parse_power()?;
                        if r == 0.0 { return None; }
                        lhs %= r;
                    } else if allow_trailing_pct || matches!(next_tok, Some(Tok::Star | Tok::Slash)) {
                        self.next();
                        lhs /= 100.0;
                    } else {
                        break;
                    }
                }
                _ => break,
            }
        }
        Some(lhs)
    }

    fn parse_power(&mut self) -> Option<f64> {
        let base = self.parse_unary()?;
        if matches!(self.peek(), Some(Tok::Caret)) {
            self.next();
            let exp = self.parse_power()?;
            return Some(base.powf(exp));
        }
        Some(base)
    }

    fn parse_unary(&mut self) -> Option<f64> {
        match self.peek() {
            Some(Tok::Plus) => {
                self.next();
                self.parse_unary()
            }
            Some(Tok::Minus) => {
                self.next();
                Some(-self.parse_unary()?)
            }
            _ => self.parse_primary(),
        }
    }

    fn parse_primary(&mut self) -> Option<f64> {
        match self.next()? {
            Tok::Num(v) => Some(v),
            Tok::LParen => {
                let v = self.parse_expr()?;
                if self.next() != Some(Tok::RParen) {
                    return None;
                }
                Some(v)
            }
            Tok::Ident(name) => {
                if name == "pi" {
                    return Some(std::f64::consts::PI);
                }
                if name == "e" {
                    return Some(std::f64::consts::E);
                }
                if self.next() != Some(Tok::LParen) {
                    return None;
                }
                let a = self.parse_expr()?;
                let mut b = None;
                if matches!(self.peek(), Some(Tok::Comma)) {
                    self.next();
                    b = Some(self.parse_expr()?);
                }
                if self.next() != Some(Tok::RParen) {
                    return None;
                }
                match (name.as_str(), b) {
                    ("sqrt", None) => Some(a.sqrt()),
                    ("abs", None) => Some(a.abs()),
                    ("sin", None) => Some(a.sin()),
                    ("cos", None) => Some(a.cos()),
                    ("tan", None) => Some(a.tan()),
                    ("ln", None) => Some(a.ln()),
                    ("log" | "log10", None) => Some(a.log10()),
                    ("log2", None) => Some(a.log2()),
                    ("floor", None) => Some(a.floor()),
                    ("ceil", None) => Some(a.ceil()),
                    ("round", None) => Some(a.round()),
                    ("pow", Some(e)) => Some(a.powf(e)),
                    ("min", Some(y)) => Some(a.min(y)),
                    ("max", Some(y)) => Some(a.max(y)),
                    _ => None,
                }
            }
            _ => None,
        }
    }
}

fn eval_math(input: &str) -> Option<f64> {
    let toks = tokenize(input)?;
    if toks.is_empty() {
        return None;
    }
    let mut parser = Parser { toks, pos: 0, depth: 0 };
    let val = parser.parse_expr()?;
    if parser.pos != parser.toks.len() {
        return None;
    }
    Some(val)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn evaluates_math_and_units() {
        assert_eq!(evaluate("(2 + 3) * 4").unwrap().formatted, "20");
        assert_eq!(evaluate("15% of 240").unwrap().formatted, "36");
        assert_eq!(evaluate("200 + 15%").unwrap().formatted, "230");
        assert_eq!(evaluate("0xff + 1").unwrap().formatted, "256");
        assert_eq!(evaluate("100 km to mi").unwrap().formatted, "62.13711922 mi");
        assert_eq!(evaluate("32 f to c").unwrap().formatted, "0 °C");
        assert!(evaluate("safari").is_none());
        assert!(evaluate("2026").is_none());
        let deep = format!("{}1{}", "(".repeat(200), ")".repeat(200));
        assert!(evaluate(&deep).is_none());
    }
}
