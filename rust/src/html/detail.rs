use super::*;

struct Pane {
    target: String,
    labelled_by: String,
    chapters: Vec<Value>,
    index: usize,
}

fn tab_target(value: &str) -> String {
    if value.starts_with('#') {
        value.to_owned()
    } else if value.is_empty() || value.contains(['/', ':', '?']) {
        String::new()
    } else {
        format!("#{value}")
    }
}

fn group_label(value: &str) -> bool {
    let name = value.replace(' ', "");
    name.ends_with('話')
        || ["全部", "番外", "單話", "单话", "卷", "單行本", "单行本"]
            .iter()
            .any(|part| name.contains(part))
}

fn info_value(row: Option<Node<'_>>, prefix: &str) -> String {
    let Some(row) = row else {
        return String::new();
    };
    let value = row
        .select(css!(".comicParticulars-right-txt"))
        .next()
        .or_else(|| row.select(css!("p")).next())
        .or_else(|| row.select(css!("span")).nth(1))
        .map(text)
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| text(row));
    clean(
        &value
            .replace(&format!("{prefix}："), "")
            .replace(&format!("{prefix}:"), ""),
    )
}

impl Page<'_> {
    pub(super) fn detail(&self) -> Value {
        let rows: Vec<_> = self
            .root
            .select(css!(".comicParticulars-title-right li"))
            .map(|node| (query(node, css!("span")), node))
            .collect();
        let row = |prefix: &str| {
            rows.iter()
                .find(|(label, _)| label.starts_with(prefix))
                .map(|(_, node)| *node)
        };
        let author_row = row("作者").unwrap_or(self.root);
        let authors = author_row
            .select(css!("a"))
            .map(text)
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" / ");
        let collect = self
            .root
            .select(css!(".comicParticulars-botton.collect"))
            .next();
        let button = collect.map(text).unwrap_or_default();
        let mut name = attr(self.root.select(css!("h6[title]")).next(), "title");
        if name.is_empty() {
            name = title(self.root);
        }

        let mut detail = json!({
            "type": "detail", "title": name, "authors": authors,
            "coverUrl": self.image(self.root.select(css!(".comicParticulars-left-img img")).next()),
            "aliases": info_value(row("別名"), "別名"),
            "authorLinks": self.links(author_row, css!("a"), false),
            "updatedAt": info_value(row("最後更新"), "最後更新"),
            "status": info_value(row("狀態"), "狀態"),
            "summary": query(self.root, css!(".intro")),
            "tags": self.links(self.root, css!(".comicParticulars-tag a"), true),
            "isCollected": !button.is_empty() && !button.contains("加入書架") && !button.contains("加入书架"),
            "startReadingHref": self.link(self.root.select(css!(r#".comicParticulars-botton[href*="/chapter/"]"#)).next()),
            "collectAction": attr(collect, "onclick"),
            "dnt": attr(self.root.select(css!("#dnt")).next(), "value"),
        });
        // Only send one copy of the chapter list across the FFI boundary.
        let groups = self.chapter_groups();
        if groups
            .iter()
            .all(|group| group["chapters"].as_array().is_none_or(Vec::is_empty))
        {
            detail["chapters"] = Value::Array(self.chapters(self.root));
        }
        detail["chapterGroups"] = Value::Array(groups);
        detail
    }

    fn chapters(&self, root: Node<'_>) -> Vec<Value> {
        let mut seen = HashSet::new();
        root.select(css!(r#"a[href*="/chapter/"]"#))
            .filter_map(|anchor| {
                let label = text(anchor);
                if label.is_empty()
                    || self
                        .rules
                        .start_reading
                        .iter()
                        .any(|word| label.contains(word))
                {
                    return None;
                }
                let href = self.link(Some(anchor));
                (!href.is_empty() && seen.insert(href.clone()))
                    .then(|| json!({"label": label, "href": href}))
            })
            .collect()
    }

    fn chapter_groups(&self) -> Vec<Value> {
        let panes: Vec<_> = self
            .root
            .select(css!(r#".tab-pane, .tab-content [role="tabpanel"]"#))
            .enumerate()
            .map(|(index, pane)| Pane {
                index,
                target: tab_target(&attr(Some(pane), "id")),
                labelled_by: tab_target(&attr(Some(pane), "aria-labelledby")),
                chapters: self.chapters(pane),
            })
            .filter(|p| !p.chapters.is_empty() || !p.target.is_empty() || !p.labelled_by.is_empty())
            .collect();

        let mut groups = Vec::new();
        let mut consumed = HashSet::new();
        let mut seen_controls = HashSet::new();
        let mut sequential = 0;
        let controls = self.root.select(css!(r#".nav-tabs a, .nav-tabs button, a[data-toggle="tab"],
            button[data-toggle="tab"], a[data-bs-toggle="tab"], button[data-bs-toggle="tab"], [role="tab"]"#));
        for (index, control) in controls.enumerate() {
            let mut label = text(control);
            if label.is_empty() {
                label = format!("列表 {}", index + 1);
            }
            let mut targets = Vec::new();
            for key in ["href", "data-target", "data-bs-target", "aria-controls"] {
                let value = tab_target(&attr(Some(control), key));
                if !value.is_empty() && !targets.contains(&value) {
                    targets.push(value);
                }
            }
            let likely = group_label(&label);
            if (targets.is_empty() && !likely)
                || !seen_controls.insert((label.clone(), targets.clone()))
            {
                continue;
            }
            let pane = panes.iter().find(|p| {
                if targets.is_empty() {
                    p.index >= sequential && !consumed.contains(&p.index)
                } else {
                    targets.contains(&p.target) || targets.contains(&p.labelled_by)
                }
            });
            if let Some(pane) = pane {
                consumed.insert(pane.index);
                sequential = pane.index + 1;
                groups.push(json!({"label": label, "chapters": pane.chapters}));
            } else if likely {
                groups.push(json!({"label": label, "chapters": []}));
            }
        }

        for pane in panes {
            if !consumed.contains(&pane.index) && !pane.chapters.is_empty() {
                groups.push(
                    json!({"label": format!("列表 {}", pane.index + 1), "chapters": pane.chapters}),
                );
            }
        }
        let mut seen = HashSet::new();
        groups.retain(|group| {
            seen.insert((group["label"].clone(), group["chapters"][0]["href"].clone()))
        });
        groups
    }
}
