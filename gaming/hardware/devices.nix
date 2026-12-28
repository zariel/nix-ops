{ pkgs, ... }:
{
  services = {
    # Enable CUPS to print documents.
    printing.enable = true;

    udev = {
      packages = with pkgs; [
        openrgb
        via
        vial
        qmk-udev-rules
        platformio-core.udev
      ];
      extraRules = ''
        # Switching the KVM back reconnects its USB keyboard and mouse even when
        # the suspended GPU misses DisplayPort hotplug. Probe from the user session.
        ACTION=="add", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_BUS}=="usb", ENV{ID_INPUT_KEYBOARD}=="1", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="gaming-display-wake.service"
        ACTION=="add", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_BUS}=="usb", ENV{ID_INPUT_MOUSE}=="1", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="gaming-display-wake.service"

        # The TP-Link UB600's Realtek controller can stop responding to LE scan
        # commands after runtime suspend, preventing bonded devices from reconnecting.
        ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="37ad", ATTR{idProduct}=="0600", TEST=="power/control", ATTR{power/control}="on"

        # Keep the power button as the primary wake source. The current logs show
        # S3/S4 wakes with broad PCIe/USB/RTC wake sources enabled.
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:01.0", ATTR{power/wakeup}="disabled"
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:01:00.0", ATTR{power/wakeup}="disabled"
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:14.0", ATTR{power/wakeup}="disabled"
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:1a.0", ATTR{power/wakeup}="disabled"
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:1c.0", ATTR{power/wakeup}="disabled"
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:1c.2", ATTR{power/wakeup}="disabled"
        ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:1c.4", ATTR{power/wakeup}="disabled"
        ACTION=="add", SUBSYSTEM=="platform", KERNEL=="rtc_cmos", ATTR{power/wakeup}="disabled"
        ACTION=="add", SUBSYSTEM=="platform", KERNEL=="ACPI000E:00", ATTR{power/wakeup}="disabled"
      '';
    };
  };

  hardware.i2c.enable = true;

  hardware.printers = {
    ensurePrinters = [
      {
        name = "Brother_MFC_L2800DW";
        description = "Brother MFC-L2800DW";
        deviceUri = "ipp://printer.cbannister.casa/ipp/print";
        model = "everywhere";
        ppdOptions.PageSize = "A4";
      }
    ];
    ensureDefaultPrinter = "Brother_MFC_L2800DW";
  };
}
