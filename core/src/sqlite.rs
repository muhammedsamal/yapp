//! Zero-dependency safe RAII wrapper around macOS system `libsqlite3`.

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int, c_void};
use std::ptr;

#[repr(C)]
struct Sqlite3 {
    _private: [u8; 0],
}

#[repr(C)]
struct Sqlite3Stmt {
    _private: [u8; 0],
}

const SQLITE_OK: c_int = 0;
const SQLITE_ROW: c_int = 100;
const SQLITE_DONE: c_int = 101;
const SQLITE_OPEN_READWRITE: c_int = 0x0000_0002;
const SQLITE_OPEN_CREATE: c_int = 0x0000_0004;
const SQLITE_OPEN_FULLMUTEX: c_int = 0x0001_0000;

// SQLITE_TRANSIENT = (void(*)(void*))-1
const SQLITE_TRANSIENT_VAL: isize = -1;

#[link(name = "sqlite3")]
extern "C" {
    fn sqlite3_open_v2(
        filename: *const c_char,
        pp_db: *mut *mut Sqlite3,
        flags: c_int,
        z_vfs: *const c_char,
    ) -> c_int;
    fn sqlite3_close(db: *mut Sqlite3) -> c_int;
    fn sqlite3_busy_timeout(db: *mut Sqlite3, ms: c_int) -> c_int;
    fn sqlite3_exec(
        db: *mut Sqlite3,
        sql: *const c_char,
        callback: *const c_void,
        arg: *mut c_void,
        errmsg: *mut *mut c_char,
    ) -> c_int;
    fn sqlite3_free(ptr: *mut c_void);
    fn sqlite3_errmsg(db: *mut Sqlite3) -> *const c_char;
    fn sqlite3_last_insert_rowid(db: *mut Sqlite3) -> i64;

    fn sqlite3_prepare_v2(
        db: *mut Sqlite3,
        z_sql: *const c_char,
        n_byte: c_int,
        pp_stmt: *mut *mut Sqlite3Stmt,
        pz_tail: *mut *const c_char,
    ) -> c_int;
    fn sqlite3_finalize(stmt: *mut Sqlite3Stmt) -> c_int;
    fn sqlite3_step(stmt: *mut Sqlite3Stmt) -> c_int;

    fn sqlite3_bind_text(
        stmt: *mut Sqlite3Stmt,
        idx: c_int,
        val: *const c_char,
        n_bytes: c_int,
        destructor: isize,
    ) -> c_int;
    fn sqlite3_bind_int64(stmt: *mut Sqlite3Stmt, idx: c_int, val: i64) -> c_int;

    fn sqlite3_column_text(stmt: *mut Sqlite3Stmt, col: c_int) -> *const u8;
    fn sqlite3_column_bytes(stmt: *mut Sqlite3Stmt, col: c_int) -> c_int;
    fn sqlite3_column_int64(stmt: *mut Sqlite3Stmt, col: c_int) -> i64;
}

pub struct Connection {
    db: *mut Sqlite3,
}

// Connection is protected by a Mutex in Storage; SQLite is also opened with FULLMUTEX.
unsafe impl Send for Connection {}

impl Connection {
    pub fn open(path: &str) -> Result<Self, String> {
        let cpath = CString::new(path).map_err(|_| "invalid db path".to_string())?;
        let mut db: *mut Sqlite3 = ptr::null_mut();
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
        let rc = unsafe { sqlite3_open_v2(cpath.as_ptr(), &mut db, flags, ptr::null()) };
        if rc != SQLITE_OK {
            let msg = if !db.is_null() {
                let s = unsafe { CStr::from_ptr(sqlite3_errmsg(db)) }
                    .to_string_lossy()
                    .into_owned();
                unsafe { sqlite3_close(db) };
                s
            } else {
                format!("sqlite3_open_v2 failed ({rc})")
            };
            return Err(msg);
        }
        unsafe {
            sqlite3_busy_timeout(db, 3000);
        }
        let conn = Self { db };
        conn.exec_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON;")?;
        Ok(conn)
    }

    pub fn exec_batch(&self, sql: &str) -> Result<(), String> {
        let csql = CString::new(sql).map_err(|_| "invalid sql".to_string())?;
        let mut errmsg: *mut c_char = ptr::null_mut();
        let rc = unsafe {
            sqlite3_exec(self.db, csql.as_ptr(), ptr::null(), ptr::null_mut(), &mut errmsg)
        };
        if rc != SQLITE_OK {
            let msg = if !errmsg.is_null() {
                let s = unsafe { CStr::from_ptr(errmsg) }.to_string_lossy().into_owned();
                unsafe { sqlite3_free(errmsg as *mut c_void) };
                s
            } else {
                self.last_error()
            };
            return Err(msg);
        }
        Ok(())
    }

    pub fn prepare(&self, sql: &str) -> Result<Statement<'_>, String> {
        let csql = CString::new(sql).map_err(|_| "invalid sql".to_string())?;
        let mut stmt: *mut Sqlite3Stmt = ptr::null_mut();
        let rc = unsafe {
            sqlite3_prepare_v2(self.db, csql.as_ptr(), -1, &mut stmt, ptr::null_mut())
        };
        if rc != SQLITE_OK || stmt.is_null() {
            return Err(self.last_error());
        }
        Ok(Statement { stmt, conn: self })
    }

    pub fn last_insert_rowid(&self) -> i64 {
        unsafe { sqlite3_last_insert_rowid(self.db) }
    }

    fn last_error(&self) -> String {
        unsafe { CStr::from_ptr(sqlite3_errmsg(self.db)) }
            .to_string_lossy()
            .into_owned()
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        if !self.db.is_null() {
            unsafe {
                sqlite3_close(self.db);
            }
            self.db = ptr::null_mut();
        }
    }
}

pub struct Statement<'a> {
    stmt: *mut Sqlite3Stmt,
    conn: &'a Connection,
}

impl<'a> Statement<'a> {
    pub fn bind_str(&mut self, idx: i32, val: &str) -> Result<(), String> {
        let rc = unsafe {
            sqlite3_bind_text(
                self.stmt,
                idx,
                val.as_ptr() as *const c_char,
                val.len() as c_int,
                SQLITE_TRANSIENT_VAL,
            )
        };
        if rc != SQLITE_OK {
            return Err(self.conn.last_error());
        }
        Ok(())
    }

    pub fn bind_i64(&mut self, idx: i32, val: i64) -> Result<(), String> {
        let rc = unsafe { sqlite3_bind_int64(self.stmt, idx, val) };
        if rc != SQLITE_OK {
            return Err(self.conn.last_error());
        }
        Ok(())
    }

    /// Execute a statement that doesn't return rows.
    pub fn execute(&mut self) -> Result<(), String> {
        let rc = unsafe { sqlite3_step(self.stmt) };
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            return Err(self.conn.last_error());
        }
        Ok(())
    }

    /// Step to next row; returns Ok(true) if a row is available, Ok(false) when done.
    pub fn step_row(&mut self) -> Result<bool, String> {
        let rc = unsafe { sqlite3_step(self.stmt) };
        match rc {
            SQLITE_ROW => Ok(true),
            SQLITE_DONE => Ok(false),
            _ => Err(self.conn.last_error()),
        }
    }

    pub fn col_i64(&self, col: i32) -> i64 {
        unsafe { sqlite3_column_int64(self.stmt, col) }
    }

    pub fn col_str(&self, col: i32) -> String {
        unsafe {
            let ptr = sqlite3_column_text(self.stmt, col);
            if ptr.is_null() {
                return String::new();
            }
            let len = sqlite3_column_bytes(self.stmt, col) as usize;
            let bytes = std::slice::from_raw_parts(ptr, len);
            String::from_utf8_lossy(bytes).into_owned()
        }
    }
}

impl<'a> Drop for Statement<'a> {
    fn drop(&mut self) {
        if !self.stmt.is_null() {
            unsafe {
                sqlite3_finalize(self.stmt);
            }
            self.stmt = ptr::null_mut();
        }
    }
}
