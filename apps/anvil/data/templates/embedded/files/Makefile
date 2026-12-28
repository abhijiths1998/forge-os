MCU = atmega328p
PORT = /dev/ttyACM0
CFLAGS = -mmcu=$(MCU) -DF_CPU=16000000UL -Os -g -Wall

all: main.hex
main.elf: main.c
	avr-gcc $(CFLAGS) -o $@ $<
main.hex: main.elf
	avr-objcopy -O ihex -R .eeprom $< $@
flash: main.hex
	avrdude -c arduino -p $(MCU) -P $(PORT) -b 115200 -U flash:w:$<
test: main.elf
	avr-size $<
debug: main.elf
	avr-objdump -S $<
