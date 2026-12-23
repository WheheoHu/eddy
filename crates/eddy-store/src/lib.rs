//! SQLite-backed local store: items, content versions, the operation log with
//! last-writer-wins merging, and a content-addressed blob directory.

mod blobs;
mod items;
mod ops;
mod schema;
mod server;
mod video_jobs;

use std::path::{Path, PathBuf};

use parking_lot::Mutex;
use rusqlite::{Connection, OptionalExtension, params};

pub use items::{ItemFilter, ItemQuery, ItemRow};
pub use ops::{BatchApplied, OpOrigin, ReadingGuard, RemoteApplied, StoredOp};
pub use schema::SCHEMA_VERSION;
pub use server::Device;
pub use video_jobs::VideoJobRecord;

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("database error: {0}")]
    Sql(#[from] rusqlite::Error),
    #[error("file error: {0}")]
    Io(#[from] std::io::Error),
    #[error("data error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("{0}")]
    Invalid(String),
    /// The data was written by a newer Eddy than this one.
    #[error(
        "This data was created by a newer version of Eddy (data format {found}, this version reads up to {supported}). Update Eddy to open it."
    )]
    Newer { found: usize, supported: usize },
}

pub type Result<T> = std::result::Result<T, StoreError>;

pub struct Store {
    conn: Mutex<Connection>,
    /// A second connection that only reads, for `read_aside`.
    reader: Mutex<Connection>,
    blobs_dir: PathBuf,
}

thread_local! {
    /// Whether this thread's queries go to the reading connection.
    static ASIDE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Puts the thread back on the main connection when `read_aside` ends,
/// however it ends.
struct AsideGuard(bool);

impl Drop for AsideGuard {
    fn drop(&mut self) {
        ASIDE.set(self.0);
    }
}

impl Store {
    /// Opens (creating if needed) the store in `dir`: `eddy.sqlite3` plus a
    /// `blobs/` directory.
    pub fn open(dir: &Path) -> Result<Self> {
        std::fs::create_dir_all(dir)?;
        let blobs_dir = dir.join("blobs");
        std::fs::create_dir_all(&blobs_dir)?;
        let mut conn = Connection::open(dir.join("eddy.sqlite3"))?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        // An older build must not write into a schema it does not know.
        let found = schema::version(&conn)?;
        if found > schema::SCHEMA_VERSION {
            return Err(StoreError::Newer {
                found,
                supported: schema::SCHEMA_VERSION,
            });
        }
        schema::migrate(&mut conn)?;
        let reader = Connection::open_with_flags(
            dir.join("eddy.sqlite3"),
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        reader.busy_timeout(std::time::Duration::from_secs(5))?;
        Ok(Store {
            conn: Mutex::new(conn),
            reader: Mutex::new(reader),
            blobs_dir,
        })
    }

    pub(crate) fn with<T>(&self, f: impl FnOnce(&mut Connection) -> Result<T>) -> Result<T> {
        let mut conn = if ASIDE.get() {
            self.reader.lock()
        } else {
            self.conn.lock()
        };
        f(&mut conn)
    }

    /// Runs `f` with every query this thread makes going to a second,
    /// read-only connection. Counting a large library takes a while, and on
    /// the one connection it would keep every other caller waiting for the
    /// lock: this is for reading an overview in the background while the
    /// interface goes on asking for single items. The journal is a WAL, so
    /// neither connection waits for the other, and what was written before
    /// `f` started is seen. Anything in `f` that writes fails.
    pub fn read_aside<T>(&self, f: impl FnOnce() -> T) -> T {
        let _back = AsideGuard(ASIDE.replace(true));
        f()
    }

    pub fn meta_get(&self, key: &str) -> Result<Option<String>> {
        self.with(|c| {
            Ok(
                c.query_row("SELECT value FROM meta WHERE key=?", [key], |r| r.get(0))
                    .optional()?,
            )
        })
    }

    pub fn meta_set(&self, key: &str, value: &str) -> Result<()> {
        self.with(|c| {
            c.execute("INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", params![key, value])?;
            Ok(())
        })
    }

    pub fn meta_delete(&self, key: &str) -> Result<()> {
        self.with(|c| {
            c.execute("DELETE FROM meta WHERE key=?", [key])?;
            Ok(())
        })
    }

    /// Stable identifier of this installation, also the HLC node name.
    pub fn device_id(&self) -> Result<String> {
        if let Some(id) = self.meta_get("device_id")? {
            return Ok(id);
        }
        let id = eddy_model::ids::new_local_id();
        self.meta_set("device_id", &id)?;
        Ok(id)
    }

    /// Settings are synced key/value pairs written through ops.
    pub fn setting(&self, key: &str) -> Result<Option<serde_json::Value>> {
        let raw: Option<String> = self.with(|c| {
            Ok(
                c.query_row("SELECT value FROM settings WHERE key=?", [key], |r| {
                    r.get(0)
                })
                .optional()?,
            )
        })?;
        Ok(raw.map(|s| serde_json::from_str(&s)).transpose()?)
    }

    pub fn upsert_account(&self, a: &eddy_model::Account) -> Result<()> {
        self.with(|c| {
            c.execute(
                "INSERT INTO accounts(id,kind,base_url,username,created_at) VALUES(?,?,?,?,?)
                 ON CONFLICT(id) DO UPDATE SET base_url=excluded.base_url, username=excluded.username",
                params![a.id, a.kind, a.base_url, a.username, a.created_at],
            )?;
            Ok(())
        })
    }

    pub fn accounts(&self) -> Result<Vec<eddy_model::Account>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT id,kind,base_url,username,created_at FROM accounts ORDER BY created_at",
            )?;
            let rows = stmt.query_map([], |r| {
                Ok(eddy_model::Account {
                    id: r.get(0)?,
                    kind: r.get(1)?,
                    base_url: r.get(2)?,
                    username: r.get(3)?,
                    created_at: r.get(4)?,
                })
            })?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    pub fn delete_account(&self, id: &str) -> Result<()> {
        self.with(|c| {
            c.execute("DELETE FROM accounts WHERE id=?", [id])?;
            Ok(())
        })
    }

    pub fn ai_usage_today(&self, day: &str) -> Result<u32> {
        self.with(|c| {
            Ok(
                c.query_row("SELECT count FROM ai_usage WHERE day=?", [day], |r| {
                    r.get::<_, u32>(0)
                })
                .optional()?
                .unwrap_or(0),
            )
        })
    }

    /// One SQLite statement arbitrates the final unit even across connections.
    pub fn reserve_ai_usage(&self, day: &str, limit: u32) -> Result<bool> {
        if limit == 0 {
            return Ok(false);
        }
        self.with(|c| {
            Ok(c.execute(
                "INSERT INTO ai_usage(day,count) VALUES(?,1)
                 ON CONFLICT(day) DO UPDATE SET count=count+1 WHERE count < ?",
                params![day, limit],
            )? == 1)
        })
    }

    pub fn add_ai_usage(&self, day: &str, n: u32) -> Result<()> {
        self.with(|c| {
            c.execute(
                "INSERT INTO ai_usage(day,count) VALUES(?,?) ON CONFLICT(day) DO UPDATE SET count=count+excluded.count",
                params![day, n],
            )?;
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests;
