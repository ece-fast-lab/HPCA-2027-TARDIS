# Programming the FPGA

| File | Contents |
|---|---|
| `tardis_vck190_gen4x8.pdi` | Prebuilt device image of the TARDIS switch for the AMD Versal VCK190 (one upstream and two downstream ports, PCIe Gen4 x8). All figures run on this image. |
| `program_fpga.tcl` | Vivado script that loads the image into the VCK190 over JTAG |

On our testbed the board is already programmed; the figure scripts never reprogram it. Follow the steps below only
to bring up the switch in another host, or after the board has lost power.

## Requirements

- Vivado 2021.2, or Vivado Lab Edition 2021.2 (use `vivado_lab` in place of `vivado`), on any machine that can reach
  the hardware server.
- The VCK190's JTAG/USB port cabled to a machine that runs the Vivado hardware server (`hw_server`). This can be the
  host itself or another machine.
- The VCK190 in a PCIe Gen4 x16 slot of the host, powered, with its boot mode set to JTAG (see the VCK190 user
  guide, UG1366).

## Steps

### 1. Start the hardware server

On the machine that the JTAG cable is attached to:

```bash
hw_server                     # listens on port 3121
```

### 2. Program the device

From the top of the repository, on a machine with Vivado:

```bash
vivado -mode batch -nolog -nojournal -source bitstream/program_fpga.tcl \
       -tclargs bitstream/tardis_vck190_gen4x8.pdi <hw_server>
```

`<hw_server>` is the `host:port` of the hardware server of step 1, for example `localhost:3121` (the default when
the argument is left out). If that server has more than one JTAG target, the script lists them and stops; give the
one of the VCK190 as a third argument, for example `'*/xilinx_tcf/Xilinx/<serial>'`.

The script prints `INFO: programming xcvc1902_1 ...` and ends with `INFO: done.` On an error
it prints a line that starts with `ERROR:` and exits with a non-zero status.

### 3. Reboot the host

Reboot the host so that the switch and the devices behind it enumerate. The image is held in the device's
configuration memory: it survives a reboot of the host as long as the board keeps power, and has to be loaded again
after the board has been powered off.

### 4. Check

```bash
lspci -d 10ee:                # the switch's upstream port (Xilinx, device b048) and its downstream ports
sw/preflight.sh               # register map, link speeds, devices behind the switch
```

The switch starts with its default policy (DRR, equal weights, no guarantees). If the PCIe addresses differ from
those of our testbed, set them in `sw/exp/env.sh` or `sw/exp/env.local.sh` (see the top-level README).


