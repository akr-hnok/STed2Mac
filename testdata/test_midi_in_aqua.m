/* test_midi_in_aqua.m

   アプリと同じコード経路の end-to-end 検証:
   sted2/sub/midi_in.c を USE_AQUA 付きでコンパイルし、
   仮想 MIDI ソースから注入したバイトが
   get_midi_data() / is_midi_in() (CoreMIDI 分岐) に届くことを確認する。
*/

#import <Foundation/Foundation.h>
#import <CoreMIDI/CoreMIDI.h>
#import <unistd.h>

/*  空のまま = CoreMIDI 入力経路 (rcdcheck.c が本来定義)  */
char midi_port_name[1024];

extern int  get_midi_data(void);
extern int  is_midi_in(void);
extern void put_midi_data(char);

/*  Stubs for the player engine (not exercised by this test)  */
int    rcpplayer_init(unsigned char *data_ptr, long data_length) { return 0; }
int    rcpplayer_next_midi_event(long *step, unsigned char **ptr, int *length, int *port) { return 0; }
double rcpplayer_step_to_microseconds(long step) { return 0; }

static int failures = 0;

#define CHECK(cond, msg) do { \
  if (cond) { printf("PASS: %s\n", msg); } \
  else { printf("FAIL: %s\n", msg); failures++; } \
} while (0)

static int
get_byte_with_timeout(int timeout_ms)
{
	int i;
	for (i = 0; i < timeout_ms; i++) {
		int b = get_midi_data();
		if (b >= 0)
			return b;
		usleep(1000);
	}
	return -2;
}

int
main(void)
{
	MIDIClientRef client;
	MIDIEndpointRef src;
	unsigned char noteon[3] = {0x91, 0x3C, 0x64};
	int i, b;

	@autoreleasepool {

	/*  1. データが無い状態 */
	CHECK(get_midi_data() == -1, "no data -> get_midi_data()=-1");
	CHECK(is_midi_in() == 0, "no data -> is_midi_in()=0");

	/*  2. 仮想キーボードを作成 (CoreMIDI の通知で自動的に接続されるはず) */
	MIDIClientCreate(CFSTR("STed2AquaPathTest"), NULL, NULL, &client);
	MIDISourceCreate(client, CFSTR("STed2 Test Keyboard 2"), &src);

	/*  ホットプラグ通知は作成スレッドのランループに届くので回す
	    (実アプリでは NSApplication のイベントループがこれに相当) */
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];

	/*  3. ノートオン ch.2 を注入 */
	{
		char pktbuf[256];
		MIDIPacketList *pl = (MIDIPacketList *)pktbuf;
		MIDIPacket *p = MIDIPacketListInit(pl);
		p = MIDIPacketListAdd(pl, sizeof(pktbuf), p, 0, 3, noteon);
		MIDIReceived(src, pl);
	}

	b = get_byte_with_timeout(2000);
	CHECK(b == 0x91, "byte 1 = 0x91 (note on ch.2)");
	b = get_byte_with_timeout(2000);
	CHECK(b == 0x3C, "byte 2 = 0x3C (note 60)");
	b = get_byte_with_timeout(2000);
	CHECK(b == 0x64, "byte 3 = 0x64 (velocity 100)");
	CHECK(get_byte_with_timeout(200) == -2, "buffer drained -> nothing more");

	/*  4. is_midi_in() がデータ有りで 1 になるか */
	{
		char pktbuf[256];
		MIDIPacketList *pl = (MIDIPacketList *)pktbuf;
		MIDIPacket *p = MIDIPacketListInit(pl);
		p = MIDIPacketListAdd(pl, sizeof(pktbuf), p, 0, 3, noteon);
		MIDIReceived(src, pl);
	}
	{
		int ok = 0;
		for (i = 0; i < 2000; i++) {
			if (is_midi_in()) { ok = 1; break; }
			usleep(1000);
		}
		CHECK(ok, "is_midi_in() becomes 1 when data arrives");
	}
	while (get_midi_data() >= 0) {}  /* drain */

	/*  5. put_midi_data (MIDI thru -> 内蔵シンセ) が落ちないこと */
	put_midi_data((char)0x90);
	put_midi_data(0x40);
	put_midi_data(0x7F);
	put_midi_data(0x40);
	put_midi_data(0x00);
	printf("PASS: put_midi_data thru exercised (no crash)\n");

	MIDIEndpointDispose(src);
	MIDIClientDispose(client);

	}

	printf("---\n%s\n", failures == 0 ? "ALL TESTS PASSED" : "SOME TESTS FAILED");
	return failures == 0 ? 0 : 1;
}
