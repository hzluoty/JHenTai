use std::cmp::Ordering;

struct Part<'a> {
    text: &'a str,
    number: Option<i64>,
}

fn parts(mut key: &str) -> Option<Vec<Part<'_>>> {
    let mut parts = Vec::new();
    while let Some(first) = key.as_bytes().first() {
        let numeric = first.is_ascii_digit();
        let end = key
            .as_bytes()
            .iter()
            .position(|b| b.is_ascii_digit() != numeric)
            .unwrap_or(key.len());
        let (text, rest) = key.split_at(end);
        // Overflow makes Dart fall back to lexical comparison for only some pairs.
        let number = if numeric {
            Some(text.parse().ok()?)
        } else {
            None
        };
        parts.push(Part { text, number });
        key = rest;
    }
    Some(parts)
}

fn compare(a: &[Part], b: &[Part]) -> Ordering {
    for (left, right) in a.iter().zip(b) {
        if left.text == right.text {
            continue;
        }
        if let (Some(x), Some(y)) = (left.number, right.number)
            && x != y
        {
            return x.cmp(&y);
        }
        return left.text.encode_utf16().cmp(right.text.encode_utf16());
    }
    a.len().cmp(&b.len())
}

pub fn sort(input: &[u8]) -> Option<Vec<u8>> {
    let names: Vec<String> = serde_json::from_slice(input).ok()?;
    let keys = names.iter().map(|s| parts(s)).collect::<Option<Vec<_>>>()?;
    let mut order: Vec<_> = (0..keys.len()).collect();
    order.sort_unstable_by(|&a, &b| compare(&keys[a], &keys[b]));
    // Dart List.sort is unstable. Let it break ties (e.g. 1.jpg and 1.png).
    if order.windows(2).any(|w| names[w[0]] == names[w[1]]) {
        return None;
    }
    serde_json::to_vec(&order).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_unicode_and_ambiguous_keys() {
        assert_eq!(
            sort(r#"["p10","p2","p02","😀","\ue000",""]"#.as_bytes()).unwrap(),
            b"[5,2,1,0,3,4]"
        );
        assert!(sort(br#"["a","a"]"#).is_none());
        assert!(sort(br#"["999999999999999999999"]"#).is_none());
    }
}
