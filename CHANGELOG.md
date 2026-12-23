# Changelog

## Unreleased

### P1 — skeleton
- Vendored Croc `76a7693` unchanged into `rtl/soc_platform/croc/`.
- Folder layout after the RISCV_APSOC project: `blocks/`, `docs/`, `fw/`,
  `scripts/`, `reports/sign_off/`.
- Tool image (`scripts/docker/Dockerfile`, `scripts/eda.sh`): IIC-OSIC-TOOLS
  2026.09 plus z3 and Accellera uvm-core.
- `scripts/run_croc_baseline.sh`: Croc's helloworld passes on Croc's own
  testbench.
