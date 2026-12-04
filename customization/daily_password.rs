use chrono::{Local, NaiveDate, Timelike};
use hbb_common::{config::Config, password_security};
use std::{sync::Mutex, time::Duration};

static PASSWORD_DATE: Mutex<Option<NaiveDate>> = Mutex::new(None);

pub fn enabled() -> bool {
    Config::get_option("rdgen-daily-temporary-password") != "N"
}

fn check_date(date: &mut Option<NaiveDate>, today: NaiveDate, daily: bool) {
    let previous = date.replace(today);
    if daily && previous.is_some_and(|day| day < today) {
        password_security::update_temporary_password();
    }
}

// All readers (including login validation) observe midnight even if the
// scheduler was suspended or the local clock/time zone has just changed.
pub fn temporary_password() -> String {
    let mut date = PASSWORD_DATE.lock().unwrap();
    check_date(&mut date, Local::now().date_naive(), enabled());
    password_security::temporary_password()
}

pub fn update_temporary_password() {
    let mut date = PASSWORD_DATE.lock().unwrap();
    *date = Some(Local::now().date_naive());
    password_security::update_temporary_password();
}

pub async fn watch_midnight() {
    loop {
        let delay = {
            let mut date = PASSWORD_DATE.lock().unwrap();
            let now = Local::now();
            check_date(&mut date, now.date_naive(), enabled());
            // Align with civil minutes, including after clock changes and sleep.
            Duration::from_secs(60 - u64::from(now.second()))
                .saturating_sub(Duration::from_nanos(u64::from(now.nanosecond())))
        };
        hbb_common::tokio::time::sleep(delay).await;
    }
}
