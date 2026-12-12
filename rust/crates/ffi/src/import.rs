use flate2::bufread::GzDecoder;
use indexmap::IndexMap;
use regex::Regex;
use serde::Deserialize;
use serde_json::value::RawValue;
use std::io::Read;
use std::sync::LazyLock;

#[derive(Deserialize)]
struct Database<'a> {
    head: Head,
    #[serde(borrow)]
    data: &'a RawValue,
}

#[derive(Deserialize)]
struct Head {
    committer: Committer,
}

#[derive(Deserialize)]
struct Committer {
    when: String,
}

#[derive(Deserialize)]
struct Group {
    namespace: String,
    data: IndexMap<String, Tag>,
}

#[derive(Deserialize)]
struct Tag {
    name: String,
    intro: String,
    links: String,
}

pub fn translations(input: &[u8]) -> Option<Vec<u8>> {
    static NAME: LazyLock<Regex> = LazyLock::new(|| {
        // Dart's dot also excludes CR and the Unicode line separators.
        Regex::new(r"[^\r\n\x{2028}\x{2029}]*>([^\r\n\x{2028}\x{2029}]+)<").unwrap()
    });
    let (current, json): (Option<String>, String) = serde_json::from_slice(input).ok()?;
    let db: Database = serde_json::from_str(&json).ok()?;
    let timestamp = db.head.committer.when;
    let mut rows = Vec::new();
    if current.as_ref() == Some(&timestamp) {
        if !db.data.get().starts_with('[') {
            return None;
        }
        return serde_json::to_vec(&(timestamp, rows)).ok();
    }
    let groups: Vec<Group> = serde_json::from_str(db.data.get()).ok()?;
    for group in &groups {
        for (key, value) in &group.data {
            let name = NAME.captures(&value.name)?.get(1)?.as_str();
            rows.push((
                &group.namespace,
                key,
                name,
                &value.name,
                &value.intro,
                &value.links,
            ));
        }
    }
    serde_json::to_vec(&(timestamp, rows)).ok()
}

pub fn counts(input: &[u8]) -> Option<Vec<u8>> {
    const LIMIT: u64 = 32 * 1024 * 1024;
    let mut gzip = GzDecoder::new(input).take(LIMIT + 1);
    let mut csv = String::new();
    if gzip.read_to_string(&mut csv).ok()? > LIMIT as usize
        || !gzip.into_inner().into_inner().is_empty()
    {
        return None;
    }
    // Only accept the upstream two-column format. Quoting and type coercion stay with Dart's CSV parser.
    let mut lines = csv.lines();
    if lines.next()? != "tag_name,len" || csv.contains('\'') {
        return None;
    }
    let mut rows = Vec::new();
    let mut any = false;
    for line in lines {
        let (key, count) = line.split_once(',')?;
        let count = count.parse::<i64>().ok()?;
        if count >= 5 {
            let trimmed = key.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}');
            if trimmed.parse::<f64>().is_ok()
                || trimmed
                    .trim_start_matches(['+', '-'])
                    .get(..2)
                    .is_some_and(|p| p.eq_ignore_ascii_case("0x"))
            {
                return None;
            }
            rows.push((key.replace('"', ""), count));
        }
        any = true;
    }
    if !any {
        return None;
    }
    serde_json::to_vec(&rows).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::{Compression, write::GzEncoder};
    use std::io::Write;

    #[test]
    fn count_threshold_and_invalid_csv() {
        let compress = |s: &str| {
            let mut gzip = GzEncoder::new(Vec::new(), Compression::fast());
            gzip.write_all(s.as_bytes()).unwrap();
            gzip.finish().unwrap()
        };
        let valid = compress("tag_name,len\nx,4\n\"a:y\",5\n,8\n");
        assert_eq!(counts(&valid).unwrap(), br#"[["a:y",5],["",8]]"#);
        assert!(counts(&valid[..valid.len() - 2]).is_none());
        for bad in ["'a,b',10", "a,5.0", "a,5,b", "1,5", "a,?", ""] {
            assert!(counts(&compress(&format!("tag_name,len\n{bad}"))).is_none());
        }
    }

    #[test]
    fn missing_tag_data_cannot_replace_the_database() {
        let data =
            r#"{"head":{"committer":{"when":"t"}},"data":[{"namespace":"x","data":{"a":{}}}]}"#;
        let request = |stamp: &str| serde_json::to_vec(&(stamp, data)).unwrap();
        assert!(translations(&request("previous")).is_none());
        assert_eq!(translations(&request("t")).unwrap(), br#"["t",[]]"#);
    }
}
