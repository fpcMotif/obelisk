use std::collections::VecDeque;
use std::path::PathBuf;
use std::time::Duration;

use coffee::{Cx, channel};
use obelisk_store::{
    CatalogueQuery, ObeliskReadStore, SessionDetailSnapshot, SessionSummary, StorageEngine,
    StoreError, StoreStats, WalWatcherHandle, watch_obelisk_wal,
};

pub const PAGE: usize = 100;
pub const MAX_PAGES: usize = 8;
const DEBOUNCE: Duration = Duration::from_millis(120);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tab {
    Sessions,
    Memories,
    Settings,
}

impl Tab {
    pub const ALL: [(Tab, &'static str, &'static str); 3] = [
        (Tab::Sessions, "tab-sessions", "Sessions"),
        (Tab::Memories, "tab-memories", "Memories"),
        (Tab::Settings, "tab-settings", "Settings"),
    ];
}

pub struct Viewer {
    pub db_path: PathBuf,
    pub error: Option<String>,
    pub tab: Tab,
    pub query: String,
    pub quiet: bool,
    pub stats: StoreStats,
    pub total: usize,
    pub selected: Option<String>,
    pub detail: Option<SessionDetailSnapshot>,
    pub refreshes: u64,
    pages: VecDeque<(usize, Vec<SessionSummary>)>,
    store: Option<ObeliskReadStore>,
    watcher: Option<WalWatcherHandle>,
}

impl Viewer {
    pub fn new(db_path: PathBuf) -> Viewer {
        Viewer {
            db_path,
            error: None,
            tab: Tab::Sessions,
            query: String::new(),
            quiet: false,
            stats: StoreStats::default(),
            total: 0,
            selected: None,
            detail: None,
            refreshes: 0,
            pages: VecDeque::new(),
            store: None,
            watcher: None,
        }
    }

    pub fn has_store(&self) -> bool {
        self.store.is_some()
    }

    pub fn watch(&mut self, cx: &mut Cx) {
        if self.watcher.is_some() {
            return;
        }
        let Ok((handle, events)) = watch_obelisk_wal(&self.db_path, DEBOUNCE) else {
            return;
        };
        let (tx, rx) = channel::<()>();
        std::thread::spawn(move || {
            while events.recv().is_ok() {
                if tx.is_closed() {
                    return;
                }
                tx.send(());
            }
        });
        cx.on_message(&cx.entity(), rx, |viewer: &mut Viewer, (), _| {
            viewer.refreshes += 1;
            viewer.refresh();
        });
        self.watcher = Some(handle);
    }

    pub fn refresh(&mut self) {
        if let Err(error) = self.try_refresh() {
            self.error = Some(error.to_string());
        }
    }

    fn try_refresh(&mut self) -> Result<(), StoreError> {
        self.pages.clear();
        if !self.db_path.exists() {
            self.store = None;
            self.stats = StoreStats::default();
            self.total = 0;
            self.selected = None;
            self.detail = None;
            return Ok(());
        }
        if self.store.is_none() {
            self.store = Some(ObeliskReadStore::open_read_only(&self.db_path)?);
        }
        if let Some(store) = &self.store {
            self.stats = store.store_stats()?;
            if let Some(id) = &self.selected {
                self.detail = Some(store.load_session_detail(id)?);
            }
        }
        self.error = None;
        self.load_page(0)
    }

    fn load_page(&mut self, page: usize) -> Result<(), StoreError> {
        let Some(store) = &self.store else {
            return Ok(());
        };
        if self.pages.iter().any(|(held, _)| *held == page) {
            return Ok(());
        }
        let query = self.query.trim();
        let found = store.query_catalogue(&CatalogueQuery {
            query: (!query.is_empty()).then(|| query.to_owned()),
            quiet: self.quiet,
            descending: true,
            offset: page * PAGE,
            limit: PAGE,
            ..CatalogueQuery::default()
        })?;
        self.total = found.total;
        self.pages.push_front((page, found.rows));
        self.pages.truncate(MAX_PAGES);
        Ok(())
    }

    pub fn show_rows(&mut self, first: usize, last: usize) {
        for page in first / PAGE..=last.min(self.total.saturating_sub(1)) / PAGE {
            if let Err(error) = self.load_page(page) {
                self.error = Some(error.to_string());
            }
        }
    }

    pub fn session(&self, row: usize) -> Option<&SessionSummary> {
        let (_, rows) = self.pages.iter().find(|(page, _)| *page == row / PAGE)?;
        rows.get(row % PAGE)
    }

    pub fn held_rows(&self) -> usize {
        self.pages.iter().map(|(_, rows)| rows.len()).sum()
    }

    pub fn find(&mut self, query: &str) {
        self.query = query.to_owned();
        self.refresh();
    }

    pub fn set_quiet(&mut self, quiet: bool) {
        self.quiet = quiet;
        self.refresh();
    }

    pub fn select(&mut self, id: &str) {
        self.selected = Some(id.to_owned());
        let Some(store) = &self.store else { return };
        match store.load_session_detail(id) {
            Ok(detail) => self.detail = Some(detail),
            Err(error) => self.error = Some(error.to_string()),
        }
    }

    pub fn back(&mut self) {
        if self.query.is_empty() {
            self.selected = None;
            self.detail = None;
        } else {
            self.find("");
        }
    }
}
