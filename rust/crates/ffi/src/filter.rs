use serde::Deserialize;

pub fn search(input: &[u8]) -> Option<Vec<u8>> {
    let (term, rows): (String, Vec<Vec<String>>) = serde_json::from_slice(input).ok()?;
    let matches: Vec<_> = rows
        .iter()
        .enumerate()
        .filter(|(_, fields)| fields.iter().any(|s| s.contains(&term)))
        .map(|(i, _)| i)
        .collect();
    serde_json::to_vec(&matches).ok()
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Pattern {
    Equal,
    Like,
    NotContain,
    Gt,
    Gte,
    St,
    Ste,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Attribute {
    Text(String),
    Score(f64),
}

#[derive(Deserialize)]
struct Rule(usize, Pattern, Attribute);

impl Rule {
    fn matches(&self, fields: &[Vec<Attribute>]) -> Option<bool> {
        use Attribute::{Score, Text};
        use Pattern::*;
        let negative = matches!(self.1, NotContain);
        for value in fields.get(self.0)? {
            let hit = match (&self.1, value, &self.2) {
                (Equal, Text(s), Text(key)) => s == key,
                (Like | NotContain, Text(s), Text(key)) => s.contains(key),
                (Gt, Score(a), Score(b)) => a > b,
                (Gte, Score(a), Score(b)) => a >= b,
                (St, Score(a), Score(b)) => a < b,
                (Ste, Score(a), Score(b)) => a <= b,
                _ => return None,
            };
            if hit {
                return Some(!negative);
            }
        }
        Some(negative)
    }
}

type FilterInput = (Vec<Vec<Rule>>, Vec<Vec<Vec<Attribute>>>);

pub fn unblocked(input: &[u8]) -> Option<Vec<u8>> {
    let (groups, items): FilterInput = serde_json::from_slice(input).ok()?;
    let mut visible = Vec::new();
    'items: for (i, fields) in items.iter().enumerate() {
        'groups: for rules in &groups {
            for rule in rules {
                if !rule.matches(fields)? {
                    continue 'groups;
                }
            }
            continue 'items;
        }
        visible.push(i);
    }
    serde_json::to_vec(&visible).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn search_does_not_cross_fields_or_fold_case() {
        assert_eq!(
            search(br#"["ab",[["a","b"],["AB"],["cab"]]]"#).unwrap(),
            b"[2]"
        );
    }

    #[test]
    fn and_within_or_between_groups_and_empty_attributes() {
        let input = br#"[[[[0,"like","ab"],[1,"gte",5]],[[0,"notContain","a"]]],[[["abc"],[4]],[["abc"],[5]],[[],[]],[["a"],[]]]]"#;
        assert_eq!(unblocked(input).unwrap(), b"[0,3]");
        assert!(unblocked(br#"[[[[0,"regex","x"]]],[]]"#).is_none());
    }
}
