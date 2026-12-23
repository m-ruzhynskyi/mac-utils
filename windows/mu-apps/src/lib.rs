//! Помощник MU Station: окна одной программы → H.264.
//!
//! Всё, что не зависит от Windows, лежит здесь отдельными модулями и проверяется на любой машине.
//! `unsafe` есть только в `win`.
#![cfg_attr(not(windows), forbid(unsafe_code))]

pub mod flow;
pub mod gate;
pub mod geo;
pub mod h264;
pub mod nv12;
pub mod state;
#[cfg(windows)]
pub mod win;
pub mod wire;

/// Замок без паники: данные за ним остаются целыми, даже если другой поток упал.
pub fn lock<T: ?Sized>(m: &std::sync::Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}
