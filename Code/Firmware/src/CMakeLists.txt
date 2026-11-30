idf_component_register(
    SRCS "main.c" "board_io.c" "status_led.c" "sd_test.c" "rtc_test.c" "wifi_ntp.c" "fpga_jtag.c" "fpga_serial.c" "spi_link.c" "selftest.c" "a2_web_input.c" "a2_screencap.c" "a2_api.c" "a2_live.c" "a2_disk.c" "a2_dbg.c" "board_cfg.c" "copper_log.c" "ssc_modem.c" "splash_store.c" "qrcodegen.c" "a2_rom.c" "printer.c" "usb_host.c"
    INCLUDE_DIRS "."
    REQUIRES esp_http_server esp_wifi esp_netif esp_timer nvs_flash spiffs app_update usb usb_host_hid mdns
)
