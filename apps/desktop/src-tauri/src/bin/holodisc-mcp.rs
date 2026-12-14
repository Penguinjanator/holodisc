//! Standalone native stdio MCP server binary (`holodisc-mcp`).
//!
//! Usage:
//!   holodisc-mcp [--read-only] [--allow-physical-burn] [--projects-dir <dir>]

use std::path::PathBuf;
use std::process;

use holodisc_desktop_lib::mcp::{McpConfig, McpServer, MCP_SERVER_VERSION};
use holodisc_desktop_lib::project::default_projects_dir;

fn print_help() {
    eprintln!(
        "holodisc-mcp {MCP_SERVER_VERSION} — Headless HoloDisc Studio MCP server (JSON-RPC 2.0 over stdio)\n\
         \n\
         OPTIONS:\n\
           --read-only             Expose only read-only tools (list_projects, inspect_project, render_preview, list_drives)\n\
           --allow-physical-burn   Allow the original CD calibration template only. Requires dry_run:false and confirm_physical_burn:true.\n\
         Use HoloDisc Studio to review, export or burn artwork. The CLI preview shows approximate placement only.\n\
           --projects-dir <PATH>   Override the .holodisc Projects library directory\n\
           --version               Print version and exit\n\
           --help, -h              Print help and exit"
    );
}

fn main() {
    let mut read_only = false;
    let mut allow_physical_burn = false;
    let mut projects_dir = default_projects_dir();

    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--read-only" => read_only = true,
            "--allow-physical-burn" => allow_physical_burn = true,
            "--projects-dir" => {
                if let Some(val) = args.next() {
                    projects_dir = PathBuf::from(val);
                } else {
                    eprintln!("Error: --projects-dir requires a path argument");
                    process::exit(2);
                }
            }
            "--version" | "-V" => {
                println!("holodisc-mcp {MCP_SERVER_VERSION}");
                return;
            }
            "--help" | "-h" => {
                print_help();
                return;
            }
            other => {
                eprintln!("Unknown argument: {other}");
                print_help();
                process::exit(2);
            }
        }
    }

    let server = McpServer::new(McpConfig {
        read_only,
        allow_physical_burn,
        projects_dir,
    });
    if let Err(err) = server.run_stdio() {
        eprintln!("holodisc-mcp stdio error: {err}");
        process::exit(1);
    }
}
