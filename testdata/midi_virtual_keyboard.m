/* midi_virtual_keyboard.m

   仮想 MIDI キーボード: "STed2 Virtual Keyboard" という名前の
   仮想 MIDI ソースを作成し、C  major スケールのノートオン/オフを
   0.5 秒間隔で送信し続ける。実機の鍵盤の代わりに STed2.app の
   入力テストへ使う。

   使い方: ./midi_virtual_keyboard [秒数]   (デフォルト 30 秒)
*/

#import <Foundation/Foundation.h>
#import <CoreMIDI/CoreMIDI.h>
#import <unistd.h>
#import <stdlib.h>
#import <stdio.h>

int
main(int argc, char **argv)
{
	@autoreleasepool {
		int seconds = (argc > 1) ? atoi(argv[1]) : 30;
		MIDIClientRef client;
		MIDIEndpointRef src;
		OSStatus sts;
		int scale[8] = {60, 62, 64, 65, 67, 69, 71, 72};
		int idx = 0;
		int t;

		sts = MIDIClientCreate(CFSTR("STed2 Virtual Keyboard"), NULL, NULL, &client);
		if (sts != noErr) { fprintf(stderr, "MIDIClientCreate failed: %d\n", (int)sts); return 1; }
		sts = MIDISourceCreate(client, CFSTR("STed2 Virtual Keyboard"), &src);
		if (sts != noErr) { fprintf(stderr, "MIDISourceCreate failed: %d\n", (int)sts); return 1; }

		fprintf(stderr, "virtual source 'STed2 Virtual Keyboard' created; sending for %d sec\n", seconds);

		for (t = 0; t < seconds * 2; t++) {
			unsigned char on[3]  = {0x90, (unsigned char)scale[idx], 100};
			unsigned char off[3] = {0x80, (unsigned char)scale[idx], 0};
			char buf[256];
			MIDIPacketList *pl = (MIDIPacketList *)buf;
			MIDIPacket *p = MIDIPacketListInit(pl);
			p = MIDIPacketListAdd(pl, sizeof(buf), p, 0, 3, on);
			p = MIDIPacketListAdd(pl, sizeof(buf), p, 0, 3, off);
			MIDIReceived(src, pl);
			fprintf(stderr, "sent note %d\n", scale[idx]);
			idx = (idx + 1) & 7;
			usleep(500000);
		}

		MIDIEndpointDispose(src);
		MIDIClientDispose(client);
	}
	return 0;
}
