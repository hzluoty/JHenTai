use std::collections::HashMap;

// Dart match offsets and lengths are UTF-16 code units, not bytes or Unicode scalars.
fn index(text: &str, key: &str) -> i64 {
    text.find(key)
        .map_or(-1, |i| text[..i].encode_utf16().count() as i64)
}

type Candidate = (
    String,
    String,
    Option<String>,
    Option<String>,
    Option<f64>,
    bool,
);
type Request = (String, String, Vec<Candidate>, Option<Vec<(String, i64)>>);

pub fn rank(input: &[u8]) -> Option<Vec<u8>> {
    let (term, lower, tags, counts): Request = serde_json::from_slice(input).ok()?;
    let frequency = counts.map(|pairs| {
        let mut map = HashMap::new();
        for (key, count) in pairs {
            map.entry(key).or_insert(count);
        }
        map
    });
    let mut rows = Vec::new();
    for (i, (namespace, key, name, intro, weight, seen)) in tags.iter().enumerate() {
        let key_at = index(key, &lower);
        let name_at = name.as_ref().map_or(-1, |s| {
            index(s, if frequency.is_some() { &lower } else { &term })
        });
        let mut score = 0.0;
        if let Some(map) = &frequency {
            score = *map.get(&format!("{namespace}:{key}")).unwrap_or(&0) as f64;
        } else {
            let value = |s: &str| {
                Some(
                    (*weight)? * (term.encode_utf16().count() + 1) as f64
                        / s.encode_utf16().count() as f64,
                )
            };
            if key_at >= 0 {
                score += value(key)? * if key_at == 0 { 2.0 } else { 1.0 };
            }
            if name_at >= 0 {
                score += value(name.as_ref()?)? * if name_at == 0 { 2.0 } else { 1.0 };
            }
            if let Some(s) = intro.as_ref().filter(|s| s.contains(&lower)) {
                score += value(s)? * 0.5;
            }
        }
        if !score.is_finite() {
            return None;
        }
        if !seen {
            rows.push((i, score, key_at, name_at));
        }
    }
    // Return original indices in input order; both paths use the app's one Dart sorter.
    serde_json::to_vec(&rows).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    #[test]
    fn utf16_and_frequency() {
        let tags = json!([
            ["a", "😀z", null, "z", 2.5, false],
            ["a", "z", "z", null, 2.5, true]
        ]);
        let run = |counts: Value| {
            let req = json!(["z", "z", tags, counts]);
            serde_json::from_slice::<Value>(&rank(req.to_string().as_bytes()).unwrap()).unwrap()
        };
        assert_eq!(run(Value::Null), json!([[0, 5.0 / 3.0 + 2.5, 2, -1]]));
        assert_eq!(run(json!([["a:😀z", 42]])), json!([[0, 42.0, 2, -1]]));
    }
}
