use std::collections::HashSet;
use std::sync::LazyLock;

use regex::Regex;
use scraper::{ElementRef as Node, Html, Selector};
use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;

// The app supplies the same selectors it installs in the WebView.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Rules {
    detail: Selector,
    rank: Selector,
    discover: Selector,
    home: Selector,
    discover_cards: Selector,
    discover_paths: Vec<String>,
    start_reading: Vec<String>,
}

// Parse fixed selectors once, including those used inside card and chapter loops.
macro_rules! css {
    ($selector:literal) => {{
        static SELECTOR: LazyLock<Selector> = LazyLock::new(|| Selector::parse($selector).unwrap());
        &*SELECTOR
    }};
}

mod detail;

struct Page<'a> {
    root: Node<'a>,
    base: Url,
    active_host: &'a str,
    allowed_hosts: &'a [Value],
    rules: Rules,
}

pub fn run(request: &Value, source: &str) -> Result<Value, String> {
    let document = Html::parse_document(source);
    let root = document.root_element();
    if request["operation"] == "searchEndpoint" {
        return Ok(search_endpoint(root));
    }

    let uri = request["uri"].as_str().ok_or("缺少页面地址")?;
    let page = Page {
        root,
        base: Url::parse(uri).map_err(|e| e.to_string())?,
        active_host: request["activeHost"].as_str().ok_or("缺少站点域名")?,
        allowed_hosts: request["allowedHosts"].as_array().ok_or("缺少站点列表")?,
        rules: Rules::deserialize(&request["rules"]).map_err(|e| e.to_string())?,
    };
    let path = page.base.path().to_ascii_lowercase();
    let mut payload = if path.contains("/chapter/") {
        page.reader()
    } else if root.select(&page.rules.detail).next().is_some() {
        page.detail()
    } else if root.select(&page.rules.rank).next().is_some() {
        page.rank()
    } else if page
        .rules
        .discover_paths
        .iter()
        .any(|p| path.starts_with(p))
        || root.select(&page.rules.discover).next().is_some()
    {
        page.discover()
    } else if path == "/" || root.select(&page.rules.home).next().is_some() {
        page.home()
    } else {
        return Err(format!(
            "当前 HTML loader 不支持解析此页面：{}",
            page.base.path()
        ));
    };
    payload["uri"] = json!(uri);
    Ok(payload)
}

fn search_endpoint(root: Node<'_>) -> Value {
    static ENDPOINT: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r#"(?m)\b(?:const|let|var)\s+countApi\s*=\s*(['"`])(/[^'"`\s]+)(['"`])[ \t]*(?:[;,]|\r?$)"#,
        )
        .unwrap()
    });
    for script in root.select(css!("script:not([src])")) {
        let source = script.text().collect::<String>();
        for captures in ENDPOINT.captures_iter(&source) {
            if captures[1] == captures[3] {
                return json!(&captures[2]);
            }
        }
    }
    Value::Null
}

#[test]
fn reads_the_complete_search_path_only_from_inline_scripts() {
    let request = json!({"operation": "searchEndpoint"});
    let html = r#"<script src="site.js">let countApi='/old';</script>
        <script>const countApi = "/api/v3/search/count";</script>"#;
    assert_eq!(run(&request, html).unwrap(), "/api/v3/search/count");
    assert_eq!(
        run(&request, "<script>let countApi = '/v1/' + name;</script>").unwrap(),
        Value::Null
    );
}

fn clean(source: &str) -> String {
    source.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn text(node: Node<'_>) -> String {
    clean(&node.text().collect::<String>())
}

fn attr(node: Option<Node<'_>>, name: &str) -> String {
    node.and_then(|element| element.attr(name))
        .map(clean)
        .unwrap_or_default()
}

fn query(root: Node<'_>, selector: &Selector) -> String {
    root.select(selector).next().map(text).unwrap_or_default()
}

fn has_class(node: Node<'_>, name: &str) -> bool {
    node.value().classes().any(|class| class == name)
}

fn title(root: Node<'_>) -> String {
    let title = query(root, css!("title"));
    if title.is_empty() {
        return "EasyCopy".into();
    }
    if let Some((name, suffix)) = title.rsplit_once('-') {
        let suffix = suffix.trim_start();
        if suffix.starts_with('拷') && suffix != "拷" {
            return name.trim_end().into();
        }
    }
    title
}

impl Page<'_> {
    fn resolve(&self, href: &str) -> String {
        if href.is_empty() || href == "#" {
            return String::new();
        }
        let Ok(mut url) = self.base.join(href) else {
            return String::new();
        };
        // Match HostManager.rewriteToCurrentHost without rewriting CDN URLs.
        if let Some(host) = url.host_str()
            && (host == self.active_host || self.allowed_hosts.iter().any(|h| h == host))
        {
            let _ = url.set_scheme("https");
            let _ = url.set_host(Some(self.active_host));
            let _ = url.set_port(None);
        }
        url.into()
    }

    fn link(&self, node: Option<Node<'_>>) -> String {
        self.resolve(&attr(node, "href"))
    }

    fn image(&self, node: Option<Node<'_>>) -> String {
        ["data-src", "data-original", "data", "src"]
            .into_iter()
            .map(|name| attr(node, name))
            .find(|value| !value.is_empty())
            .map(|source| self.resolve(&source))
            .unwrap_or_default()
    }

    fn links(&self, root: Node<'_>, selector: &Selector, tags: bool) -> Vec<Value> {
        root.select(selector)
            .filter_map(|anchor| {
                let mut label = text(anchor);
                if tags && label.starts_with('#') {
                    label.remove(0);
                }
                let href = self.link(Some(anchor));
                (!label.is_empty() && !href.is_empty())
                    .then(|| json!({"label": label, "href": href}))
            })
            .collect()
    }

    fn cards(&self, root: Node<'_>, selector: &Selector) -> Vec<Value> {
        let mut seen = HashSet::new();
        let mut items = Vec::new();
        for anchor in root.select(selector) {
            let href = self.link(Some(anchor));
            if href.is_empty() || seen.contains(&href) {
                continue;
            }
            let card = std::iter::once(anchor)
                .chain(anchor.ancestors().filter_map(Node::wrap))
                .find(|node| {
                    node.value().classes().any(|class| {
                        matches!(
                            class,
                            "exemptComic_Item"
                                | "dailyRecommendation-box"
                                | "col-auto"
                                | "topThree"
                                | "carousel-item"
                        )
                    })
                })
                .or_else(|| anchor.parent().and_then(Node::wrap))
                .unwrap_or(anchor);
            let mut name = attr(card.select(css!("[title]")).next(), "title");
            if name.is_empty() {
                name = [
                    css!(".edit-txt"),
                    css!(".twoLines"),
                    css!(".dailyRecommendation-txt"),
                    css!(".threeLines"),
                ]
                .into_iter()
                .map(|s| query(card, s))
                .find(|t| !t.is_empty())
                .unwrap_or_else(|| text(anchor));
            }
            if name.is_empty() {
                continue;
            }
            let subtitle = [
                css!(".exemptComicItem-txt-span"),
                css!(".dailyRecommendation-span"),
                css!(".oneLines"),
            ]
            .into_iter()
            .map(|s| query(card, s))
            .find(|t| !t.is_empty())
            .unwrap_or_default();
            items.push(json!({
                "title": name, "href": href, "subtitle": subtitle,
                "secondaryText": query(card, css!(".update span")),
                "coverUrl": self.image(card.select(css!("img")).next()),
                "authorLinks": self.links(card, css!(r#"a[href*="/author/"]"#), false),
            }));
            seen.insert(href);
        }
        items
    }

    fn home(&self) -> Value {
        let mut sections = Vec::new();
        for header in self.root.select(css!(".index-all-icon")) {
            let name = query(header, css!(".index-all-icon-left-txt"));
            if name.is_empty() || name.contains("排行榜") {
                continue;
            }
            let Some(row) = header
                .next_siblings()
                .filter_map(Node::wrap)
                .find(|node| has_class(*node, "row"))
            else {
                continue;
            };
            let items = self.cards(row, css!(r#"a[href*="/comic/"]"#));
            if !items.is_empty() {
                sections.push(json!({
                    "title": name, "items": items,
                    "href": self.link(header.select(css!(".index-all-icon-right a")).next()),
                }));
            }
        }
        json!({"type": "home", "title": "首页", "sections": sections})
    }

    fn filters(&self) -> Vec<(String, Vec<Value>)> {
        self.root
            .select(css!(".classify-txt-all"))
            .filter_map(|group| {
                let label = query(group, css!("dt")).replace([':', '：'], "");
                let options: Vec<_> = group
                    .select(css!(".classify-right a"))
                    .filter_map(|anchor| {
                        let mut name = query(anchor, css!("dd"));
                        if name.is_empty() {
                            name = text(anchor);
                        }
                        let href = self.link(Some(anchor));
                        (!name.is_empty() && !href.is_empty()).then(|| {
                            json!({
                                "label": name, "href": href,
                                "active": anchor.select(css!(".active")).next().is_some()
                            })
                        })
                    })
                    .collect();
                (!label.is_empty() && !options.is_empty()).then_some((label, options))
            })
            .collect()
    }

    fn discover(&self) -> Value {
        let items = self.cards(self.root, &self.rules.discover_cards);
        let pager = self.root.select(css!(".page-all")).next().map(|node| json!({
            "currentLabel": query(node, css!(".page-all-item.active a")),
            "totalLabel": node.select(css!(".page-total")).last().map(text),
            "prevHref": self.link(node.select(css!(".prev a")).next().or_else(|| node.select(css!(".prev-all a")).next())),
            "nextHref": self.link(node.select(css!(".next a")).next().or_else(|| node.select(css!(".next-all a")).next())),
        }));
        let filters: Vec<_> = self
            .filters()
            .into_iter()
            .map(|(label, options)| json!({"label": label, "options": options}))
            .collect();
        let mut page = json!({
            "type": "discover", "title": title(self.root), "filters": filters,
            "items": items, "pager": pager,
        });
        if items.is_empty() {
            page["inlineList"] = json!(attr(
                self.root
                    .select(css!(".exemptComicList .exemptComic-box"))
                    .next(),
                "list"
            ));
        }
        page
    }

    fn rank(&self) -> Value {
        let mut seen = HashSet::new();
        let mut items = Vec::new();
        for card in self.root.select(css!(".ranking-all-box")) {
            let href = self.link(card.select(css!(r#"a[href*="/comic/"]"#)).next());
            let title_node = card.select(css!(".threeLines")).next();
            let mut name = attr(title_node, "title");
            if name.is_empty() {
                name = title_node.map(text).unwrap_or_default();
            }
            if name.is_empty() || href.is_empty() || !seen.insert(href.clone()) {
                continue;
            }
            let trend = match card.select(css!(".update-icon")).next() {
                Some(n) if has_class(n, "up") => "up",
                Some(n) if has_class(n, "end") => "down",
                _ => "stable",
            };
            items.push(json!({
                "title": name, "href": href, "trend": trend,
                "rankLabel": query(card, css!(".ranking-all-icon")),
                "authors": query(card, css!(".oneLines")),
                "heat": query(card, css!(".update span")),
                "coverUrl": self.image(card.select(css!("img")).next()),
            }));
        }
        let mut name = query(self.root, css!(".ranking-box-title span"));
        if name.is_empty() {
            name = title(self.root);
        }
        let categories: Vec<_> = self
            .filters()
            .into_iter()
            .flat_map(|(_, options)| options)
            .collect();
        let periods: Vec<_> = self
            .root
            .select(css!(".rankingTime a"))
            .filter_map(|anchor| {
                let label = text(anchor);
                let href = self.link(Some(anchor));
                (!label.is_empty() && !href.is_empty()).then(|| {
                    json!({
                        "label": label, "href": href, "active": has_class(anchor, "active"),
                    })
                })
            })
            .collect();
        json!({
            "type": "rank", "title": name, "categories": categories,
            "periods": periods, "items": items,
        })
    }

    fn reader(&self) -> Value {
        let header = query(self.root, css!("h4.header"));
        let page_title = title(self.root);
        let headers: Vec<_> = header
            .split('/')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        let titles: Vec<_> = page_title
            .split('-')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        let comic = headers
            .first()
            .or_else(|| titles.first())
            .copied()
            .unwrap_or(&page_title);
        let chapter = if headers.len() > 1 {
            headers[1..].join("/")
        } else {
            titles.get(1..).unwrap_or_default().join(" - ")
        };
        let mut seen = HashSet::new();
        let images: Vec<_> = self
            .root
            .select(css!(".comicContent-list img"))
            .map(|image| self.image(Some(image)))
            .filter(|url| !url.is_empty() && seen.insert(url.clone()))
            .collect();
        json!({
            "type": "reader", "title": if header.is_empty() { &page_title } else { &header },
            "comicTitle": comic, "chapterTitle": chapter, "imageUrls": images,
            "progressLabel": query(self.root, css!(".comicContent-footer-txt span")),
            "prevHref": self.link(self.root.select(css!(".comicContent-prev:not(.index):not(.list) a[href]")).next()),
            "nextHref": self.link(self.root.select(css!(".comicContent-next a[href]")).next()),
            "catalogHref": self.link(self.root.select(css!(".comicContent-prev.list a[href]")).next()),
        })
    }
}
