//! Всё, что трогает Windows. Только здесь есть `unsafe`.
pub mod capture;
pub mod encoder;
pub mod log;
pub mod run;
pub mod sys;

/// COM-указатель для другого потока.
pub(crate) struct Shared<T>(pub T);
// SAFETY: сюда кладём только объекты, которые Microsoft разрешает звать из любого потока:
// устройство D3D11 (со включённой защитой), объекты Media Foundation и захвата.
unsafe impl<T> Send for Shared<T> {}
// SAFETY: то же.
unsafe impl<T> Sync for Shared<T> {}
impl<T> Shared<T> {
    pub fn get(&self) -> &T {
        &self.0
    }
}
