# RV32M Multiply/Divide Regression

Run from the repository root:

```powershell
cmd /c tb\run_mul_dsp_stress.cmd
```

This uses the generated `mult_gen_0` VHDL simulation model and Vivado's
precompiled IP libraries, not a replacement behavioral multiplier. RTL and
`performance_check` are not modified. Generated images, assembly listings,
snapshots and logs are all under `tb/mul_dsp_stress/build/`.

Default coverage:

- 11,200 independently calculated arithmetic vectors: all eight RV32M operations.
  Includes divide-by-zero, INT_MIN / -1, truncation toward zero, signed remainder,
  and quotient/remainder boundaries. Multiplication uses the actual IP latency;
  division waits for completion and checks that changing inputs cannot corrupt it.
- 22 CPU batches: boundaries, randomized operands, dependent multiplication
  and division chains, mixed M/ALU chains, destination/source aliases, x0,
  load/store hazards, signed subword loads, M-produced addresses, branches,
  JAL/JALR, and CSR forwarding.
- Every CPU batch checks each GPR writeback and store, then all 8,192 RAM words.
  Each batch runs twice, including reset during an active M operation.
- Unit checks also cancel each division variant during preparation, calculation,
  and completion, and verify restart after cancellation/reset and invalid instructions.
- 38 trap cases: each M variant immediately before ECALL, EBREAK,
  illegal instruction and MRET; older misaligned load/store canceling M operations;
  branch flush canceling wrong-path M operations and ECALL. Checks mcause, mepc,
  handler-visible result, commit counts, resumed result and wrong-path stores.

Current Vivado path defaults to `E:/AMDDesignTools/2026.1/Vivado/bin`. Override:

```powershell
cmd /c tb\run_mul_dsp_stress.cmd --vivado-bin E:/AMDDesignTools/2026.1/Vivado/bin
cmd /c tb\run_mul_dsp_stress.cmd --seed 0x12345678 --unit-pairs 10000 --random-pairs 512
```

The script checks that core `PIPELINE_STAGE`, IP configuration and generated
model latency match. Regenerate IP output products after changing its settings.
The multiplier checks automatically follow the actual IP latency; division
has its own variable-latency completion checks. The
simulation library version is read from the generated model. It is functional simulation,
not timing signoff or exhaustive verification of all trap/CSR interactions.

A nonzero exit code or missing final `PASS` means failure. Inspect the named log
and corresponding `.asm` listing in `build` for the first incorrect writeback.

The old combinational-multiplier tests formerly in `performance_check` have
been replaced by this suite. Their generated results are retained in
`legacy_results/` for reference and are not executed against the new IP.
