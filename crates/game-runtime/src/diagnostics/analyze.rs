//! Post-crash log analyzer: scans the tail of a game's Wine/engine log for
//! high-confidence failure signatures and produces a plain-English diagnosis
//! with a concrete next step for the player.
use crate::diagnostics::{Game, game_log};
use obelisk_core::Platform;
use std::{
    fs::File,
    io::{Read, Seek, SeekFrom},
    path::Path,
};

/// Maximum tail bytes inspected when diagnosing a crash log.
const MAX_ANALYZE_BYTES: u64 = 512 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CrashKind {
    MissingDll,
    IllegalInstructionAvx,
    GpuDeviceLost,
    OutOfMemory,
    D3d12InitFailed,
    CrossProcessSwapchain,
    WineLockTimeout,
    RunawayProcessGuard,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CrashDiagnosis {
    pub kind: CrashKind,
    pub title: String,
    pub summary: String,
    pub suggestion: String,
    pub detail: Option<String>,
}

/// Analyzes the most recently modified Windows/Mac log for `game`.
pub fn analyze_game_log(home: &Path, game: Game<'_>) -> Option<CrashDiagnosis> {
    let win = game_log(home, game, Platform::Windows);
    let mac = game_log(home, game, Platform::Mac);
    let candidate = match (modified(&win), modified(&mac)) {
        (Some(w), Some(m)) if m > w => mac,
        (Some(_), _) => win,
        (None, Some(_)) => mac,
        (None, None) => return None,
    };
    let text = read_tail(&candidate, MAX_ANALYZE_BYTES)?;
    analyze_log_text(&text)
}

/// Analyzes raw log text and returns the highest-confidence crash diagnosis, if any.
pub fn analyze_log_text(text: &str) -> Option<CrashDiagnosis> {
    // 1. Runaway process guard intervention (most specific Obelisk-emitted line).
    if text.contains("obelisk: runaway Wine process guard terminated") {
        return Some(CrashDiagnosis {
            kind: CrashKind::RunawayProcessGuard,
            title: "Runaway background processes stopped".to_owned(),
            summary: "Obelisk stopped this session because the game spawned an abnormal number of Wine processes.".to_owned(),
            suggestion: "Try switching engines (e.g. Linux Engine / FEX vs. Rosetta) or verifying the game files.".to_owned(),
            detail: None,
        });
    }

    // 2. Missing DLL reported by Wine's loader.
    if let Some(dll) = find_missing_dll(text) {
        let lower = dll.to_ascii_lowercase();
        let suggestion = if lower.starts_with("vcruntime")
            || lower.starts_with("msvcp")
            || lower.starts_with("mfc")
            || lower.starts_with("concrt")
        {
            "Install the Visual C++ Redistributable or verify the game's files in Obelisk."
        } else if lower.starts_with("d3dcompiler")
            || lower.starts_with("d3dx")
            || lower.starts_with("xinput")
            || lower.starts_with("xaudio")
        {
            "Verify the game files or try switching graphics backends (D3DMetal vs. DXMT)."
        } else {
            "Verify the game files in Obelisk or check if a required Windows runtime is missing from the prefix."
        };
        return Some(CrashDiagnosis {
            kind: CrashKind::MissingDll,
            title: format!("Missing Windows library ({dll})"),
            summary: format!("The game could not start because Windows library \"{dll}\" was not found or failed to load."),
            suggestion: suggestion.to_owned(),
            detail: Some(dll),
        });
    }

    // 3. Illegal instruction / AVX mismatch.
    if text.contains("0xc000001d")
        || text.contains("c000001d")
        || text.contains("STATUS_ILLEGAL_INSTRUCTION")
        || text.contains("SIGILL")
    {
        return Some(CrashDiagnosis {
            kind: CrashKind::IllegalInstructionAvx,
            title: "Unsupported CPU instruction (AVX / Illegal Instruction)".to_owned(),
            summary: "The game executed a CPU instruction (exception 0xc000001d) that the current translator could not run.".to_owned(),
            suggestion: "Try switching between Rosetta and the Linux Engine (FEX) in Launch Settings.".to_owned(),
            detail: Some("0xc000001d".to_owned()),
        });
    }

    // 4. Out of memory / VRAM exhaustion.
    if contains_any_ascii_ci(
        text,
        &[
            "DXGI_ERROR_OUT_OF_MEMORY",
            "E_OUTOFMEMORY",
            "out of video memory",
            "Ran out of memory allocating",
        ],
    ) {
        return Some(CrashDiagnosis {
            kind: CrashKind::OutOfMemory,
            title: "Out of graphics memory (VRAM)".to_owned(),
            summary: "The game ran out of available unified graphics memory while allocating resources.".to_owned(),
            suggestion: "Lower in-game texture quality, reduce Render Resolution in Launch Settings, or close other GPU-heavy Mac apps.".to_owned(),
            detail: None,
        });
    }

    // 5. GPU device lost / command buffer hang.
    if contains_any_ascii_ci(
        text,
        &[
            "DXGI_ERROR_DEVICE_REMOVED",
            "DXGI_ERROR_DEVICE_HUNG",
            "DXGI_ERROR_DEVICE_RESET",
            "kIOGPUCommandBufferCallbackErrorTimeout",
            "MTLCommandBufferStatusError",
        ],
    ) {
        return Some(CrashDiagnosis {
            kind: CrashKind::GpuDeviceLost,
            title: "GPU driver reset or hang".to_owned(),
            summary: "The graphics device timed out or reset (DXGI_ERROR_DEVICE_REMOVED / HUNG).".to_owned(),
            suggestion: "Try turning off Ray Tracing or DLSS-to-MetalFX, or switching between D3DMetal and DXMT in Launch Settings.".to_owned(),
            detail: None,
        });
    }

    // 6. Direct3D 12 device creation failure.
    if contains_any_ascii_ci(
        text,
        &[
            "D3D12CreateDevice failed",
            "DirectX 12 is not supported",
            "DX12 is not supported",
        ],
    ) {
        return Some(CrashDiagnosis {
            kind: CrashKind::D3d12InitFailed,
            title: "DirectX 12 initialization failed".to_owned(),
            summary: "The game failed to initialize DirectX 12 with the current graphics backend.".to_owned(),
            suggestion: "Select D3DMetal as the graphics backend in Launch Settings (DXMT only supports DirectX 10/11), or pass -dx11 in launch arguments.".to_owned(),
            detail: None,
        });
    }

    // 7. Cross-process swapchain (often Chromium/NW.js/Electron or anti-cheat overlay).
    if text.contains("CreateSwapChain: cross-process swapchain") {
        return Some(CrashDiagnosis {
            kind: CrashKind::CrossProcessSwapchain,
            title: "Cross-process graphics swapchain error".to_owned(),
            summary: "The game attempted to present a GPU surface across separate processes, which failed under Wine.".to_owned(),
            suggestion: "For web/Electron/NW.js games, try adding --in-process-gpu or --disable-gpu in Launch Arguments.".to_owned(),
            detail: None,
        });
    }

    // 8. Repeated Wine critical-section lock timeout (deadlock).
    let timeout_count = text.matches("wait timed out in thread").count();
    if timeout_count >= 2 {
        return Some(CrashDiagnosis {
            kind: CrashKind::WineLockTimeout,
            title: "Game froze (Wine thread deadlock)".to_owned(),
            summary: format!("Wine reported {timeout_count} thread lock timeouts before the game exited."),
            suggestion: "Try switching engines (Linux Engine / FEX vs. Rosetta) or attach the captured thread dump in a bug report.".to_owned(),
            detail: None,
        });
    }

    None
}

fn find_missing_dll(text: &str) -> Option<String> {
    for line in text.lines().rev() {
        if let Some((_, rest)) = line.split_once(":err:module:import_dll Library ")
            && let Some((dll, _)) = rest.split_once(" (which is needed by ")
            && rest.ends_with(") not found")
            && !dll.contains(['/', '\\'])
            && !dll.is_empty()
        {
            return Some(dll.to_owned());
        }
        if let Some((_, rest)) = line.split_once(":err:module:LdrInitializeThunk \"")
            && let Some((dll, tail)) = rest.split_once("\" failed to initialize")
            && tail.contains("aborting")
            && !dll.contains(['/', '\\'])
            && !dll.is_empty()
        {
            return Some(dll.to_owned());
        }
    }
    None
}

fn contains_any_ascii_ci(haystack: &str, needles: &[&str]) -> bool {
    let lower = haystack.to_ascii_lowercase();
    needles
        .iter()
        .any(|needle| lower.contains(&needle.to_ascii_lowercase()))
}

fn read_tail(path: &Path, max_bytes: u64) -> Option<String> {
    let mut file = File::open(path).ok()?;
    let len = file.metadata().ok()?.len();
    if len == 0 {
        return None;
    }
    if len > max_bytes {
        file.seek(SeekFrom::Start(len - max_bytes)).ok()?;
    }
    let mut bytes = Vec::with_capacity(len.min(max_bytes) as usize);
    file.read_to_end(&mut bytes).ok()?;
    Some(String::from_utf8_lossy(&bytes).into_owned())
}

fn modified(path: &Path) -> Option<std::time::SystemTime> {
    std::fs::metadata(path).ok()?.modified().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_missing_vcpp_dll() {
        let log = "0124:err:module:import_dll Library MSVCP140_1.dll (which is needed by L\"Z:\\\\game.exe\") not found\n";
        let diag = analyze_log_text(log).unwrap();
        assert_eq!(diag.kind, CrashKind::MissingDll);
        assert_eq!(diag.detail.as_deref(), Some("MSVCP140_1.dll"));
        assert!(diag.suggestion.contains("Visual C++"));
    }

    #[test]
    fn detects_illegal_instruction_avx() {
        let log = "wine: Unhandled illegal instruction at address 0000000140012345 (thread 0100), status 0xc000001d\n";
        let diag = analyze_log_text(log).unwrap();
        assert_eq!(diag.kind, CrashKind::IllegalInstructionAvx);
    }

    #[test]
    fn detects_gpu_device_removed_and_oom() {
        let diag = analyze_log_text("Fatal error: DXGI_ERROR_DEVICE_HUNG during Present\n").unwrap();
        assert_eq!(diag.kind, CrashKind::GpuDeviceLost);

        let oom = analyze_log_text("Ran out of memory allocating 536870912 bytes\n").unwrap();
        assert_eq!(oom.kind, CrashKind::OutOfMemory);
    }

    #[test]
    fn detects_d3d12_cross_process_and_lock_timeout() {
        let dx12 = analyze_log_text("Error: DirectX 12 is not supported on this GPU\n").unwrap();
        assert_eq!(dx12.kind, CrashKind::D3d12InitFailed);

        let swap = analyze_log_text("CreateSwapChain: cross-process swapchain unsupported\n").unwrap();
        assert_eq!(swap.kind, CrashKind::CrossProcessSwapchain);

        let lock = analyze_log_text("0100: wait timed out in thread 0100\n0104: wait timed out in thread 0104\n").unwrap();
        assert_eq!(lock.kind, CrashKind::WineLockTimeout);
    }

    #[test]
    fn clean_log_returns_none() {
        let log = "obelisk: engine=wine-macos graphics=d3dmetal voile=1.0\nGame exited cleanly.\n";
        assert!(analyze_log_text(log).is_none());
    }
}
