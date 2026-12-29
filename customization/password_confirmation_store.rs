//! Windows user-scoped Credential Manager storage. Never store account passwords.
#[cfg(windows)]
mod platform {
    use std::{ffi::c_void, ptr};
    #[repr(C)]
    struct Credential {
        flags: u32, kind: u32, target: *mut u16, comment: *mut u16,
        written: [u32; 2], size: u32, blob: *mut u8, persist: u32,
        count: u32, attributes: *mut c_void, alias: *mut u16, user: *mut u16,
    }
    #[link(name = "Advapi32")]
    extern "system" {
        fn CredReadW(target: *const u16, kind: u32, flags: u32, result: *mut *mut Credential) -> i32;
        fn CredWriteW(credential: *const Credential, flags: u32) -> i32;
        fn CredDeleteW(target: *const u16, kind: u32, flags: u32) -> i32;
        fn CredFree(buffer: *mut c_void);
    }
    fn target() -> Vec<u16> {
        let name = if cfg!(test) { "StatusDesk/AccountConfirmation/Test/v1\0" } else { "StatusDesk/AccountConfirmation/v1\0" };
        name.encode_utf16().collect()
    }
    pub fn clear() { unsafe { CredDeleteW(target().as_ptr(), 1, 0); } }
    pub fn read() -> String {
        let mut credential = ptr::null_mut();
        unsafe {
            if CredReadW(target().as_ptr(), 1, 0, &mut credential) == 0 { return String::new(); }
            let value = if !credential.is_null() && (*credential).size <= 2560 && !(*credential).blob.is_null() {
                String::from_utf8(std::slice::from_raw_parts((*credential).blob, (*credential).size as usize).to_vec()).unwrap_or_default()
            } else { String::new() };
            CredFree(credential.cast());
            value
        }
    }
    pub fn write(value: &str) {
        if value.len() > 2560 { clear(); return; }
        let mut name = target();
        let credential = Credential { flags: 0, kind: 1, target: name.as_mut_ptr(), comment: ptr::null_mut(),
            written: [0; 2], size: value.len() as u32, blob: value.as_ptr() as *mut u8,
            persist: 2, count: 0, attributes: ptr::null_mut(), alias: ptr::null_mut(), user: ptr::null_mut() };
        if unsafe { CredWriteW(&credential, 0) } == 0 { clear(); }
    }
}
pub fn clear() { #[cfg(windows)] platform::clear(); }
fn eligible(value: &str) -> bool {
    let Ok(data) = serde_json::from_str::<serde_json::Value>(value) else { return false; };
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_millis() as u64;
    data["remember_day"].as_bool() == Some(true)
        && data["expires"].as_u64().is_some_and(|expires| expires > now && expires - now <= 90_000_000)
        && data["scope"].as_str().is_some_and(|scope| !scope.is_empty())
        && data["grant"].as_str().is_some_and(|grant| !grant.is_empty())
}
pub fn read() -> String {
    #[cfg(windows)] {
        let value = platform::read();
        if eligible(&value) { return value; }
        platform::clear();
    }
    String::new()
}
pub fn write(value: &str) {
    #[cfg(windows)] {
        if eligible(value) { platform::write(value); } else { platform::clear(); }
    }
    #[cfg(not(windows))] let _ = value;
}

#[cfg(test)]
mod tests {
    use super::*;
    fn entry(day: bool, offset: i64) -> String {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as i64;
        serde_json::json!({"scope":"test-account-server", "grant":"test-confirmation", "remember_day":day, "expires":now + offset}).to_string()
    }
    #[test]
    fn only_valid_day_confirmations_are_persistent() {
        assert!(eligible(&entry(true, 60_000)));
        assert!(!eligible(&entry(false, 60_000)));
        assert!(!eligible(&entry(true, -1)));
        assert!(!eligible(&entry(true, 91_000_000)));
        assert!(!eligible("{}"));
        assert!(!eligible("corrupt"));
    }
    #[cfg(windows)]
    #[test]
    fn credential_round_trip_and_revocation() {
        clear();
        let value = entry(true, 60_000);
        write(&value);
        assert_eq!(read(), value);
        write(&entry(false, 60_000));
        assert!(read().is_empty());
        write(&value);
        clear();
        assert!(read().is_empty());
        platform::write(&entry(true, -1));
        assert!(read().is_empty());
        assert!(platform::read().is_empty());
    }
}
