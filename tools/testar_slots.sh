#!/usr/bin/env bash
# Testa no PC o hiddriver/usb_slots.h: a memória fixa dos controles.
# SABOTA=primeiro (o primeiro livre, sem descanso) ou SABOTA=ocupado (entrega lugar em uso): o teste tem de falhar.
set -euo pipefail
RAIZ=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp "$RAIZ/hiddriver/usb_slots.h" "$T/"
case "${SABOTA:-}" in
	primeiro) sed -i 's/rested > longest/false/' "$T/usb_slots.h" ;;
	ocupado) sed -i 's/InterlockedCompareExchange(&s->inUse, 1, 0) == 0/true/; s/!g_usbSlots\[i\].inUse/true/' "$T/usb_slots.h" ;;
esac
if [ -n "${SABOTA:-}" ] && cmp -s "$RAIZ/hiddriver/usb_slots.h" "$T/usb_slots.h"; then echo "a sabotagem não pegou"; exit 2; fi
cat > "$T/t.cpp" <<'X'
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <thread>
#include <vector>
#include <atomic>
typedef uint8_t BYTE; typedef uint32_t DWORD; typedef int32_t LONG;
#define __declspec(x) x
#define align(n) __attribute__((aligned(n)))
static LONG InterlockedIncrement(volatile LONG* p) { return __sync_add_and_fetch(p, 1); }
static LONG InterlockedExchange(volatile LONG* p, LONG v) { return __atomic_exchange_n(p, v, __ATOMIC_SEQ_CST); }
static LONG InterlockedCompareExchange(volatile LONG* p, LONG v, LONG c) { return __sync_val_compare_and_swap(p, c, v); }
static void __lwsync() { __sync_synchronize(); }
struct HidControllerExtension { BYTE b[124]; };
#include "usb_slots.h"
#define EXIGE(c) do { if (!(c)) { printf("ERRO linha %d: %s\n", __LINE__, #c); exit(1); } } while (0)
int main() {
	// liga e desliga ao acaso, até 4 ao mesmo tempo: nunca repete um em uso, vem zerado, e quem sai descansa
	UsbSlot* em[4] = {}; long saiu[USB_SLOT_COUNT]; for (long& v : saiu) v = -1000;
	long tomadas = 0, menor = 1000;
	srand(1);
	g_usbSlotClock = 0x7FFFFFF0; for (DWORD& v : g_usbSlotReleased) v = 0x7FFFFFF0; // o relógio dá a volta no meio
	for (int i = 0; i < 200000; i++) {
		int k = rand() % 4;
		if (em[k]) { saiu[em[k] - g_usbSlots] = tomadas; ReleaseUsbSlot(em[k]); em[k] = nullptr; continue; }
		UsbSlot* s = TakeUsbSlot(); tomadas++;
		EXIGE(s && (uintptr_t)s->report % 128 == 0);
		for (UsbSlot* o : em) EXIGE(o != s);
		for (BYTE b : s->report) EXIGE(b == 0);
		for (BYTE b : s->ext.b) EXIGE(b == 0);
		long d = tomadas - saiu[s - g_usbSlots]; if (d < menor) menor = d;
		memset(s->report, 0xAA, sizeof s->report); memset(&s->ext, 0xBB, sizeof s->ext);
		em[k] = s;
	}
	EXIGE(menor >= USB_SLOT_COUNT - 4);
	for (UsbSlot* s : em) ReleaseUsbSlot(s);
	ReleaseUsbSlot(nullptr);
	// cheio: recusa, e volta a entregar quando um sai
	
	UsbSlot* todos[USB_SLOT_COUNT];
	for (UsbSlot*& s : todos) { s = TakeUsbSlot(); EXIGE(s >= g_usbSlots && s < g_usbSlots + USB_SLOT_COUNT); }
	EXIGE(TakeUsbSlot() == nullptr);
	ReleaseUsbSlot(todos[7]); EXIGE(TakeUsbSlot() == todos[7]);
	for (UsbSlot* s : todos) ReleaseUsbSlot(s);
	// duas portas ao mesmo tempo
	static std::atomic<int> dono[USB_SLOT_COUNT]; std::vector<std::thread> ts;
	for (int t = 0; t < 4; t++) ts.emplace_back([] { for (int i = 0; i < 200000; i++) {
		UsbSlot* s = TakeUsbSlot(); EXIGE(s); EXIGE(dono[s - g_usbSlots]++ == 0); dono[s - g_usbSlots]--; ReleaseUsbSlot(s); } });
	for (auto& t : ts) t.join();
	printf("certo: %ld conexões, o lugar que menos descansou esperou %ld; %u bytes no total\n", tomadas, menor, (unsigned)sizeof g_usbSlots);
}
X
g++ -std=c++17 -O1 -g -fwrapv -w -pthread -o "$T/t" "$T/t.cpp" && timeout 60 "$T/t"
