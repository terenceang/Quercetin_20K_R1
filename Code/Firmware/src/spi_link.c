/*
 * spi_link - SPI link to FPGA, ESP32 side (PRD 12).
 *
 * SPI2 slave, mode 0, LEN-byte frames. COPPER_IRQ goes high when a buffer is
 * queued (post_setup) and low when the transaction ends (post_trans), as in PRD 12.2.
 */
#include <inttypes.h>
#include <stdbool.h>
#include "spi_link.h"
#include "boards_pins.h"
#include "driver/gpio.h"
#include "driver/spi_slave.h"
#include "esp_log.h"
#include "soc/gpio_reg.h"

_Static_assert(PIN_COPPER_IRQ < 32, "IRQ callbacks write GPIO bank 0");

static void IRAM_ATTR irq_high(spi_slave_transaction_t *t) { REG_WRITE(GPIO_OUT_W1TS_REG, 1u << PIN_COPPER_IRQ); }
static void IRAM_ATTR irq_low(spi_slave_transaction_t *t)  { REG_WRITE(GPIO_OUT_W1TC_REG, 1u << PIN_COPPER_IRQ); }

void spi_link_slave_init(int len)
{
    const gpio_config_t irq = { .pin_bit_mask = 1ULL << PIN_COPPER_IRQ, .mode = GPIO_MODE_OUTPUT };
    ESP_ERROR_CHECK(gpio_config(&irq));
    gpio_set_level(PIN_COPPER_IRQ, 0);
    const spi_bus_config_t bus = {
        .mosi_io_num = PIN_SPI_MOSI, .miso_io_num = PIN_SPI_MISO, .sclk_io_num = PIN_SPI_SCK,
        .quadwp_io_num = -1, .quadhd_io_num = -1, .max_transfer_sz = len,
    };
    const spi_slave_interface_config_t slv = {
        .mode = 0, .spics_io_num = PIN_SPI_CS, .queue_size = 1,
        .post_setup_cb = irq_high, .post_trans_cb = irq_low,
    };
    ESP_ERROR_CHECK(spi_slave_initialize(SPI2_HOST, &bus, &slv, SPI_DMA_CH_AUTO));
}
