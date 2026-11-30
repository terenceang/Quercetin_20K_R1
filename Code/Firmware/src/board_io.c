/*
 * board_io.c - the one definition of Copper's board-level I/O helpers.
 *
 * boards_pins.h used to hold `static` state and the inline accessors, which
 * gave every translation unit its own private copy: a console `host off`
 * updated fpga_serial.c's copy and /api/host kept reporting "on" from
 * a2_api.c's.  The state lives here now, so there is one copy.
 */
#include "boards_pins.h"

static bool s_usb_host_pwr = true;

void usb_host_power_set(bool enable)
{
    s_usb_host_pwr = enable;
    gpio_set_level(PIN_USB_HOST_EN, enable ? 1 : 0);
}

bool usb_host_power_get(void)
{
    return s_usb_host_pwr;
}

bool usb_host_fault_get(void)
{
    /* TPS2051C /FLT is open drain, active low. */
    return gpio_get_level(PIN_USB_HOST_FLT) == 0;
}
