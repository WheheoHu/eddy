/// Services the host platform provides to the engine. Secrets go to the
/// platform keychain; the engine never stores them in its database.
pub trait Platform: Send + Sync {
    /// False when a missing value cannot be distinguished from a denied read.
    fn secrets_available(&self) -> bool {
        true
    }
    fn secret_get(&self, key: &str) -> Option<String>;
    fn secret_set(&self, key: &str, value: &str) -> bool;
    fn secret_delete(&self, key: &str) -> bool;
    /// Bundle stores override this to publish all changes with one write.
    /// Simpler platforms compensate completed writes if a later one fails.
    fn secret_update(&self, changes: &[(&str, Option<&str>)]) -> bool {
        let write = |key: &str, value: Option<&str>| match value {
            Some(v) => self.secret_set(key, v),
            None => self.secret_delete(key),
        };
        let mut undo: Vec<(&str, Option<String>)> = Vec::new();
        for &(key, value) in changes {
            let old = self.secret_get(key);
            if !write(key, value) {
                for (key, old) in undo.into_iter().rev() {
                    if !write(key, old.as_deref()) {
                        self.log(LogLevel::Error, "Credential rollback failed");
                    }
                }
                return false;
            }
            undo.push((key, old));
        }
        true
    }

    /// Forgets every secret, for signing out.
    fn secret_clear(&self) -> bool;
    fn log(&self, _level: LogLevel, _message: &str) {}
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LogLevel {
    Debug,
    Info,
    Warn,
    Error,
}

/// In-memory platform for tests and headless tools.
#[derive(Default)]
pub struct MemoryPlatform {
    secrets: parking_lot::Mutex<std::collections::HashMap<String, String>>,
}

impl Platform for MemoryPlatform {
    fn secret_get(&self, key: &str) -> Option<String> {
        self.secrets.lock().get(key).cloned()
    }

    fn secret_set(&self, key: &str, value: &str) -> bool {
        self.secrets
            .lock()
            .insert(key.to_string(), value.to_string());
        true
    }

    fn secret_delete(&self, key: &str) -> bool {
        self.secrets.lock().remove(key);
        true
    }

    fn secret_clear(&self) -> bool {
        self.secrets.lock().clear();
        true
    }
}

impl dyn Platform + '_ {
    pub(crate) fn delete_secret(&self, key: &str) -> crate::Result<()> {
        self.secret_delete(key).then_some(()).ok_or_else(|| {
            crate::EngineError::Invalid("Could not remove the saved credential.".into())
        })
    }
}

pub fn account_secret_key(account_id: &str) -> String {
    format!("account:{account_id}")
}
