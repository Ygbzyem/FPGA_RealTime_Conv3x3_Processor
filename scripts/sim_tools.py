"""
sim_tools.py - run a Verilog testbench with Vivado xsim (default) or Icarus
=============================================================================
Shared by scripts/run_sim.py and tb/axi_wrapper/run_axis_tb.py.

xsim flow (Vivado simulator, Windows or Linux):
    xvlog <sources>                          compile into <workdir>/xsim.dir
    xelab <top> -s sim -generic_top K=V      elaborate the snapshot "sim"
    xsim  sim -R -testplusarg K=V            run until $finish, then quit
Every command runs inside <workdir> (under build/), so the xsim.dir, *.log,
*.pb and *.jou files never land in the repository root.

Finding Vivado: the tools are taken from PATH if xvlog is there, otherwise
from $XILINX_VIVADO/bin, otherwise from the newest install found in
C:/Xilinx/Vivado/<ver>/bin, C:/AMDDesignTools/<ver>/Vivado/bin (Windows) or
/tools/Xilinx/Vivado/<ver>/bin, /opt/Xilinx/Vivado/<ver>/bin (Linux).
Override with:  --vivado-bin "C:/Xilinx/Vivado/2023.2/bin"
=============================================================================
"""

import os
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build" / "sim"

# (folder that holds the version folders, pattern below it)
_INSTALLS = (
    ("C:/Xilinx/Vivado", "*/bin"),
    ("C:/AMDDesignTools", "*/Vivado/bin"),
    ("/tools/Xilinx/Vivado", "*/bin"),
    ("/opt/Xilinx/Vivado", "*/bin"),
)


def add_sim_args(ap):
    """Add --sim / --vivado-bin to an argparse parser."""
    ap.add_argument("--sim", choices=("xsim", "iverilog"), default="xsim",
                    help="simulator (default: Vivado xsim)")
    ap.add_argument("--vivado-bin", help="folder with xvlog/xelab/xsim "
                    "(default: PATH, $XILINX_VIVADO/bin, or newest install)")


def _find_vivado_bin(hint=None):
    if hint:
        return Path(hint)
    exe = shutil.which("xvlog")
    if exe:
        return Path(exe).parent
    if os.environ.get("XILINX_VIVADO"):
        return Path(os.environ["XILINX_VIVADO"]) / "bin"
    found = []                     # (version tuple, bin folder)
    for base, pattern in _INSTALLS:
        for p in Path(base).glob(pattern) if Path(base).is_dir() else ():
            ver = p.relative_to(base).parts[0]          # e.g. "2023.2"
            found.append((tuple(int(x) for x in ver.split(".") if x.isdigit()), p))
    return max(found)[1] if found else None


def _tool(bin_dir, name):
    """Full path of a Vivado tool (xvlog.bat on Windows)."""
    for ext in (".bat", ".exe", ""):
        p = bin_dir / (name + ext)
        if p.is_file():
            return str(p)
    return None


def check_simulator(sim, vivado_bin=None):
    """Return the tool table for the chosen simulator or raise SystemExit."""
    if sim == "iverilog":
        if not (shutil.which("iverilog") and shutil.which("vvp")):
            raise SystemExit("iverilog/vvp not found on PATH")
        return {"iverilog": shutil.which("iverilog"), "vvp": shutil.which("vvp")}
    bin_dir = _find_vivado_bin(vivado_bin)
    tools = {t: _tool(bin_dir, t) for t in ("xvlog", "xelab", "xsim")} if bin_dir else {}
    if not tools or None in tools.values():
        raise SystemExit(
            "Vivado xsim not found. Either add the Vivado bin folder to PATH, set "
            "XILINX_VIVADO, or pass --vivado-bin \"C:/Xilinx/Vivado/<version>/bin\".")
    print(f"  simulator: Vivado xsim ({bin_dir})")
    return tools


def _run(cmd, cwd):
    cmd = [str(c) for c in cmd]
    print("  $ " + " ".join(cmd))
    if os.name == "nt":
        # Vivado tools are .bat files: cmd.exe splits unquoted arguments at
        # "=", ";" and ",", so quote those (e.g. -generic_top "IMG_W=64").
        cmd = " ".join(f'"{c}"' if any(ch in c for ch in " =;,") else c for c in cmd)
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)


def simulate(tools, sources, top, workdir, generics=None, plusargs=None):
    """Compile + elaborate + run one testbench.

    sources  : list of Verilog files (absolute paths)
    top      : top-level testbench module
    workdir  : folder where the simulator runs (relative $readmemh / $fopen
               paths in the testbench are resolved from here)
    generics : {parameter: value} override of the top-level parameters
    plusargs : {name: value}  -> +name=value ($value$plusargs)
    Returns (ok, stdout). ok is False if compile/elaboration failed; the
    caller decides PASS/FAIL from the testbench messages in stdout.
    """
    generics = generics or {}
    plusargs = plusargs or {}
    workdir = Path(workdir)
    workdir.mkdir(parents=True, exist_ok=True)
    sources = [Path(s).resolve() for s in sources]
    # Files with a `timescale go first: the directive then also covers the
    # RTL files that follow in the same xvlog call. Otherwise xelab 2020.2
    # stops with "[XSIM 43-4099] Module ... doesn't have a timescale".
    sources = [p.as_posix() for p in sorted(
        sources, key=lambda p: "`timescale" not in p.read_text(errors="ignore"))]

    if "iverilog" in tools:
        vvp = workdir / "sim.vvp"
        cmd = [tools["iverilog"], "-g2012", "-s", top, "-o", vvp]
        for k, v in generics.items():
            cmd += ["-P", f"{top}.{k}={v}"]
        r = _run(cmd + sources, workdir)
        if r.returncode:
            return False, r.stdout + r.stderr
        r = _run([tools["vvp"], "-n", vvp] + [f"+{k}={v}" for k, v in plusargs.items()], workdir)
        return r.returncode == 0, r.stdout + r.stderr

    r = _run([tools["xvlog"], "--log", "xvlog.log"] + sources, workdir)
    if r.returncode:
        return False, r.stdout + r.stderr
    cmd = [tools["xelab"], top, "-s", "sim", "-debug", "off", "--log", "xelab.log"]
    for k, v in generics.items():
        cmd += ["-generic_top", f"{k}={v}"]
    r = _run(cmd, workdir)
    if r.returncode:
        return False, r.stdout + r.stderr
    cmd = [tools["xsim"], "sim", "-R", "--log", "xsim.log"]
    for k, v in plusargs.items():
        cmd += ["-testplusarg", f"{k}={v}"]
    r = _run(cmd, workdir)
    return r.returncode == 0, r.stdout + r.stderr
