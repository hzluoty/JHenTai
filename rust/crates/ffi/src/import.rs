use flate2::bufread::GzDecoder;
use std::io::Read;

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
}
