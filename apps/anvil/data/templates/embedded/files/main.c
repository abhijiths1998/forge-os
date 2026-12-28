#include <avr/io.h>
#include <util/delay.h>

int main(void) {
    DDRB |= _BV(DDB5);
    for (;;) {
        PINB = _BV(PINB5);
        _delay_ms(500);
    }
}
