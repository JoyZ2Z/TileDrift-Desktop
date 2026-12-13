// This code is largely taken verbatim from this repository: https://github.com/Ciantic/AltTabAccessor
// which the author Jari Pennanen (Ciantic) has kindly made available with the MIT license, available
// in full here: https://github.com/Ciantic/AltTabAccessor/blob/main/LICENSE.txt

mod interfaces;

use interfaces::CLSID_ImmersiveShell;
use interfaces::IApplicationViewCollection;
use interfaces::IServiceProvider;

use std::ffi::c_void;

use windows::Win32::Foundation::HWND;
use windows::Win32::System::Com::CLSCTX_ALL;
use windows::Win32::System::Com::COINIT_MULTITHREADED;
use windows::Win32::System::Com::CoCreateInstance;
use windows::Win32::System::Com::CoInitializeEx;
use windows::Win32::System::Com::CoUninitialize;
use windows_core::Interface;

// A shell restart or a pre-existing apartment must not unwind through the C ABI.
// Only balance a successful CoInitializeEx (including S_FALSE).
struct ComInit(bool);
impl Drop for ComInit {
    fn drop(&mut self) {
        if self.0 {
            unsafe { CoUninitialize() }
        }
    }
}
thread_local! {
    static COM_INIT: ComInit = ComInit(unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) }.is_ok());
}

fn change_cloak(hwnd: HWND, cloak_type: u32, flags: i32) -> windows_core::Result<()> {
    COM_INIT.with(|_| {
        // SAFETY: QueryService returns an owned reference for this IID on success.
        unsafe {
            let provider: IServiceProvider =
                CoCreateInstance(&CLSID_ImmersiveShell, None, CLSCTX_ALL)?;
            let mut obj = std::ptr::null_mut::<c_void>();
            provider
                .query_service(
                    &IApplicationViewCollection::IID,
                    &IApplicationViewCollection::IID,
                    &mut obj,
                )
                .ok()?;
            if obj.is_null() {
                return Err(windows::Win32::Foundation::E_POINTER.into());
            }
            let collection = IApplicationViewCollection::from_raw(obj);
            let mut view = None;
            collection.get_view_for_hwnd(hwnd, &mut view).ok()?;
            let view = view.ok_or(windows::Win32::Foundation::E_POINTER)?;
            view.set_cloak(cloak_type, flags).ok()
        }
    })
}

pub(crate) fn try_set_cloak(hwnd: HWND, cloak_type: u32, flags: i32) -> bool {
    match change_cloak(hwnd, cloak_type, flags) {
        Ok(()) => true,
        Err(err) => {
            tracing::warn!(?hwnd, flags, %err, "shell rejected cloak change");
            false
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn SetCloak(hwnd: HWND, cloak_type: u32, flags: i32) {
    try_set_cloak(hwnd, cloak_type, flags);
}
