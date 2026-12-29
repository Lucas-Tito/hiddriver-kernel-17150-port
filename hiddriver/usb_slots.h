#pragma once
// Fixed memory for the controllers this driver takes over.
//
// HidAddDevice and HidRemoveDevice run inside the kernel's USB enumeration, holding the device
// node's spinlock. The heap takes a lock of its own: if the code we interrupted holds it, the USB
// stack stops (and the internal Wi-Fi with it). So nothing there may call new, malloc or free
// (docs/threads-e-contextos.md, rule 1); each connection takes one of these slots instead.
//
// The free slot released longest ago goes first. The endpoints are never closed (see
// HidRemoveDeviceHook), so a late transfer may still write to the report buffer of a controller
// that is gone: with 4 controllers at most, a slot rests for at least 28 connections.
//
// Each report buffer fills one 128 byte cache line of its own, so it never crosses a page and
// invalidating it after a transfer cannot touch a neighbour. A slot is 256 bytes, 8 KB in all.
#define USB_SLOT_COUNT 32
#define USB_REPORT_MAX 64 // full speed interrupt packets; the buffer keeps the spare half it always had

struct __declspec(align(128)) UsbSlot {
	BYTE report[USB_REPORT_MAX * 2];
	HidControllerExtension ext;
	volatile LONG inUse;
};

typedef char UsbSlotSizeCheck[sizeof(UsbSlot) == 256 ? 1 : -1];

static UsbSlot g_usbSlots[USB_SLOT_COUNT];
static DWORD g_usbSlotReleased[USB_SLOT_COUNT]; // g_usbSlotClock when it was released, 0 = never used
static volatile LONG g_usbSlotClock;

// A zeroed slot, or nullptr if all are taken.
static UsbSlot* TakeUsbSlot() {
	for (int tries = 0; tries < USB_SLOT_COUNT; tries++) {
		DWORD now = (DWORD)g_usbSlotClock, longest = 0;
		int best = -1;
		for (int i = 0; i < USB_SLOT_COUNT; i++) {
			DWORD rested = now - g_usbSlotReleased[i];
			if (!g_usbSlots[i].inUse && (best < 0 || rested > longest)) {
				best = i;
				longest = rested;
			}
		}
		if (best < 0)
			return nullptr;
		UsbSlot* s = &g_usbSlots[best];
		if (InterlockedCompareExchange(&s->inUse, 1, 0) == 0) { // else another port got it first
			__lwsync();
			memset(s->report, 0, sizeof(s->report));
			memset(&s->ext, 0, sizeof(s->ext));
			return s;
		}
	}
	return nullptr;
}

// The contents stay: the kernel may still look at them.
static void ReleaseUsbSlot(UsbSlot* s) {
	if (!s)
		return;
	g_usbSlotReleased[s - g_usbSlots] = (DWORD)InterlockedIncrement(&g_usbSlotClock);
	__lwsync();
	InterlockedExchange(&s->inUse, 0);
}
