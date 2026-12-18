use regex::Regex;
use scraper::{ElementRef, Html, Selector};
use serde::Serialize;
use std::sync::LazyLock;

macro_rules! selector {
    ($css:literal) => {{
        static S: LazyLock<Selector> = LazyLock::new(|| Selector::parse($css).unwrap());
        &*S
    }};
}
macro_rules! pattern {
    ($re:literal) => {{
        static RE: LazyLock<Regex> = LazyLock::new(|| Regex::new($re).unwrap());
        &*RE
    }};
}

fn capture<'a>(re: &Regex, s: &'a str) -> Option<&'a str> {
    Some(re.captures(s)?.get(1)?.as_str())
}

// serde_json silently encodes non-finite floats as null. Preserve Dart's result by replaying.
fn finite(s: &str) -> Option<f64> {
    s.parse::<f64>().ok().filter(|v| v.is_finite())
}

fn document(input: &[u8]) -> Option<Html> {
    let html: String = serde_json::from_slice(input).ok()?;
    if html.contains('\0') {
        return None;
    }
    Some(Html::parse_document(&html))
}

pub fn image(input: &[u8]) -> Option<Vec<u8>> {
    let doc = document(input)?;
    let img = doc.select(selector!("#img")).next()?;
    let style = img.attr("style")?;
    let url = img.attr("src")?;
    let width = finite(capture(pattern!(r"width:([0-9]+)px"), style)?)?;
    let height = finite(capture(pattern!(r"height:([0-9]+)px"), style)?)?;
    let href = doc.select(selector!("#i6 div a")).next()?.attr("href")?;
    let hash = capture(pattern!(r"f_shash=([A-Za-z_0-9]+)"), href)?;
    let original = doc
        .select(selector!("#i6 a[id]"))
        .next()
        .and_then(|a| a.parent())
        .and_then(|p| p.next_siblings().find_map(ElementRef::wrap))
        .and_then(|s| s.select(selector!("a")).next());
    let original_url = original.and_then(|a| a.attr("href"));
    let size = original
        .map(|a| a.text().collect::<String>())
        .unwrap_or_default();
    let dims = pattern!(r"([0-9]+) x ([0-9]+)").captures(&size);
    let (original_width, original_height) = match dims {
        Some(d) => (Some(finite(&d[1])?), Some(finite(&d[2])?)),
        None => (None, None),
    };
    let onclick = doc.select(selector!("#loadfail")).next()?.attr("onclick")?;
    let reload = capture(
        pattern!(r"return nl\('([^\n\r\x{2028}\x{2029}]*)'\)"),
        onclick,
    )?;
    serde_json::to_vec(&(
        url,
        width,
        height,
        hash,
        original_url,
        original_width,
        original_height,
        reload,
    ))
    .ok()
}

#[derive(Serialize)]
struct Thumbnail<'a> {
    href: &'a str,
    url: &'a str,
    width: f64,
    height: f64,
    offset: Option<f64>,
    hash: Option<&'a str>,
}

fn styled<'a>(el: ElementRef<'a>, modern: bool) -> Option<Thumbnail<'a>> {
    let (anchor, div) = if modern {
        (el, el.select(selector!("div[style]")).next()?)
    } else {
        (
            el.select(selector!("div > a")).next()?,
            el.select(selector!("div")).next()?,
        )
    };
    let style = div.attr("style")?;
    let url = capture(pattern!(r"url\(([^\n\r\x{2028}\x{2029}]+)\)"), style)?;
    let x = capture(pattern!(r"\) -([0-9]+)?px "), style);
    let offset = match x {
        Some(n) => Some(finite(n)?),
        None if modern => None,
        None => Some(0.0),
    };
    let width = capture(pattern!(r"width:([0-9]+)?px"), style).unwrap_or("0");
    let height = capture(pattern!(r"height:([0-9]+)?px"), style).unwrap_or("0");
    Some(Thumbnail {
        href: anchor.attr("href").unwrap_or(""),
        url,
        width: finite(width)?,
        height: finite(height)? - 1.0,
        offset,
        hash: if modern {
            div.attr("data-orghash")
        } else {
            None
        },
    })
}

fn large(el: ElementRef<'_>) -> Option<Thumbnail<'_>> {
    let url = el.select(selector!("a > img")).next()?.attr("src")?;
    let mut parts = url.split('-').skip(2);
    Some(Thumbnail {
        href: el.select(selector!("a")).next()?.attr("href").unwrap_or(""),
        url,
        width: parts.next()?.parse::<u32>().ok()? as f64,
        height: parts.next()?.parse::<u32>().ok()? as f64,
        offset: None,
        hash: None,
    })
}

pub fn thumbnails(input: &[u8]) -> Option<Vec<u8>> {
    let doc = document(input)?;
    let desc = doc
        .select(selector!(".gtb > .gpc"))
        .next()?
        .text()
        .collect::<String>()
        .replace(',', "");
    let range = pattern!(r"Showing ([0-9]+) - ([0-9]+) of ([0-9]+) images").captures(&desc)?;
    let from = range[1].parse::<i64>().ok()? - 1;
    let to = range[2].parse::<i64>().ok()? - 1;
    let count = range[3].parse::<i64>().ok()?;
    let current = doc
        .select(selector!(".ptds > a"))
        .next()?
        .text()
        .collect::<String>()
        .trim()
        .parse::<i64>()
        .ok()?;
    let mut pages = 0_i64;
    if let Some(tr) = doc.select(selector!(".ptt > tbody > tr")).next() {
        let cells: Vec<_> = tr.child_elements().collect();
        if !cells.is_empty() {
            let a = cells[cells.len().checked_sub(2)?]
                .select(selector!("a"))
                .next()?;
            pages = a.text().collect::<String>().trim().parse().ok()?;
        }
    }
    let (modern, thumbs) = thumbnail_rows(&doc)?;
    serde_json::to_vec(&(from, to, count, current, pages, modern, thumbs)).ok()
}

pub fn thumbnail_list(input: &[u8]) -> Option<Vec<u8>> {
    let doc = document(input)?;
    // Dart splits classes on spaces and trims each token; scraper splits on ASCII whitespace.
    if doc
        .select(selector!("#gdt, #gdt > [class]"))
        .filter_map(|el| el.attr("class"))
        .any(|s| !s.is_ascii() || s.bytes().any(|b| b.is_ascii_control()))
    {
        return None;
    }
    serde_json::to_vec(&thumbnail_rows(&doc)?).ok()
}

fn thumbnail_rows(doc: &Html) -> Option<(bool, Vec<Thumbnail<'_>>)> {
    let root = doc.select(selector!("#gdt")).next()?;
    let modern = root.value().classes().next().is_some();
    let thumbs = if modern {
        root.select(selector!("a"))
            .map(|el| styled(el, true))
            .collect::<Option<Vec<_>>>()?
    } else {
        let mut small = doc.select(selector!("#gdt > .gdtm")).peekable();
        if small.peek().is_some() {
            small
                .map(|el| styled(el, false))
                .collect::<Option<Vec<_>>>()?
        } else {
            doc.select(selector!("#gdt > .gdtl"))
                .map(large)
                .collect::<Option<Vec<_>>>()?
        }
    };
    Some((modern, thumbs))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn standalone_thumbnails_need_no_pagination() {
        let html = br#""<div id=gdt class=gt200><a href=x><div style='background:url(y)'></div></a></div>""#;
        assert!(thumbnails(html).is_none());
        let rows: serde_json::Value =
            serde_json::from_slice(&thumbnail_list(html).unwrap()).unwrap();
        assert_eq!(rows[1][0]["url"], "y");
        assert!(
            thumbnail_list(br#""<div id=gdt><div class='gdtm\tother'></div></div>""#).is_none()
        );
    }

    #[test]
    fn incomplete_pages_are_replayed_by_dart() {
        assert!(image(br#""<div id=pane_images></div>""#).is_none());
        assert!(thumbnails(br#""<div id=gdt></div>""#).is_none());
    }
}
