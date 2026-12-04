// The preparation test inserts the generated policy and the two login hooks.
extern crate self as hbb_common;
pub use tokio;
use std::sync::{atomic::{AtomicUsize, Ordering}, Mutex};
static OPTION: Mutex<String> = Mutex::new(String::new());
static GENERATION: AtomicUsize = AtomicUsize::new(1);
pub mod config {
    pub struct Config;
    impl Config {
        pub fn get_option(key: &str) -> String {
            assert_eq!(key, "rdgen-daily-temporary-password");
            super::OPTION.lock().unwrap().clone()
        }
    }
}
pub mod password_security {
    use super::*;
    pub fn temporary_enabled() -> bool { true }
    pub fn temporary_password() -> String { GENERATION.load(Ordering::SeqCst).to_string() }
    pub fn update_temporary_password() { GENERATION.fetch_add(1, Ordering::SeqCst); }
}
use password_security as password;
mod rdgen_daily_password {
    include!("policy.rs");
    pub fn simulate_sleep() {
        *PASSWORD_DATE.lock().unwrap() = Local::now().date_naive().pred_opt();
    }
}
struct Connection { ip: &'static str }
impl Connection {
    // GENERATED_FAILURE_COUNTER
    fn authorized(&self) {
        // GENERATED_AUTHORIZATION
    }
}

#[test]
fn rotation_rules() {
    use rdgen_daily_password::{temporary_password as read, update_temporary_password as rotate};
    let c = Connection { ip: "test" };
    assert!(rdgen_daily_password::enabled());
    let initial = read();
    for _ in 0..9 { c.check_update_temporary_password(false); }
    c.authorized();
    for _ in 0..9 { c.check_update_temporary_password(false); }
    assert_eq!(read(), initial);
    c.check_update_temporary_password(false);
    let after_ten = read();
    assert_ne!(after_ten, initial);
    rotate();
    assert_ne!(read(), after_ten);

    rdgen_daily_password::simulate_sleep();
    let before = GENERATION.load(Ordering::SeqCst);
    std::thread::scope(|s| {
        for _ in 0..8 { s.spawn(read); }
    });
    assert_eq!(GENERATION.load(Ordering::SeqCst), before + 1);
    c.authorized();
    assert_eq!(GENERATION.load(Ordering::SeqCst), before + 1);

    *OPTION.lock().unwrap() = "N".into();
    rdgen_daily_password::simulate_sleep();
    let current = read();
    assert_eq!(GENERATION.load(Ordering::SeqCst), before + 1);
    c.authorized();
    assert_ne!(read(), current);
}
