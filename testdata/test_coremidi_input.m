/* test_coremidi_input.m

   CoreMIDI 入力パス (sted2/sub/aqua/CoreMIDIRCPPlayer.m に追加した
   coremidi_input_*) の end-to-end 検証ハーネス。

   仮想 MIDI ソース (MIDISourceCreate) を作り、そこから
   MIDIReceived() でノートオン等を注入すると、STed2 側の入力ポートに
   届いて coremidi_input_get_byte() で読めることを確認する。

   CoreMIDIRCPPlayer.m が参照するプレイヤーエンジン系シンボルは
   入力テストでは使わないのでスタブで潰す。
*/

#import <Foundation/Foundation.h>
#import <CoreMIDI/CoreMIDI.h>
#import <unistd.h>

extern int  coremidi_input_get_byte(void);
extern int  coremidi_input_available(void);
extern void coremidi_input_init(void);
extern void coremidi_input_rescan(void);
extern void coremidi_synth_put_byte(char c);

/*  Stubs for the player engine (not exercised by this test)  */
int    rcpplayer_init(unsigned char *data_ptr, long data_length) { return 0; }
int    rcpplayer_next_midi_event(long *step, unsigned char **ptr, int *length, int *port) { return 0; }
double rcpplayer_step_to_microseconds(long step) { return 0; }

static int failures = 0;

#define CHECK(cond, msg) do { \
  if (cond) { printf("PASS: %s\n", msg); } \
  else { printf("FAIL: %s\n", msg); failures++; } \
} while (0)

/*  最大 timeout_ms 待って 1 バイト読む。読めなければ -2  */
static int
get_byte_with_timeout(int timeout_ms)
{
	int i;
	for (i = 0; i < timeout_ms; i++) {
		int b = coremidi_input_get_byte();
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
	OSStatus sts;
	unsigned char noteon[3] = {0x90, 0x40, 0x7F};
	unsigned char stream[7] = {0x80, 0x40, 0x00, 0x41, 0x00, 0x42, 0x00};
	int i, b;

	@autoreleasepool {

	/*  1. STed2 側の入力ポートを初期化 */
	coremidi_input_init();
	CHECK(coremidi_input_available() == 0, "no data -> available()=0");
	CHECK(coremidi_input_get_byte() == -1, "no data -> get_byte()=-1");

	/*  2. 仮想ソースを作って STed2 に再スキャンさせる */
	sts = MIDIClientCreate(CFSTR("STed2InputTest"), NULL, NULL, &client);
	CHECK(sts == noErr, "test client created");
	sts = MIDISourceCreate(client, CFSTR("STed2 Test Keyboard"), &src);
	CHECK(sts == noErr, "virtual source created");

	/*  ホットプラグ通知は非同期なので、決定的にするため明示的に再スキャン */
	coremidi_input_rescan();

	/*  3. ノートオンを注入 */
	{
		char pktbuf[256];
		MIDIPacketList *pl = (MIDIPacketList *)pktbuf;
		MIDIPacket *p = MIDIPacketListInit(pl);
		p = MIDIPacketListAdd(pl, sizeof(pktbuf), p, 0, 3, noteon);
		MIDIReceived(src, pl);
	}

	b = get_byte_with_timeout(2000);
	CHECK(b == 0x90, "byte 1 = 0x90 (note on)");
	b = get_byte_with_timeout(2000);
	CHECK(b == 0x40, "byte 2 = 0x40 (note 64)");
	b = get_byte_with_timeout(2000);
	CHECK(b == 0x7F, "byte 3 = 0x7F (velocity 127)");
	b = get_byte_with_timeout(200);
	if (b == -2) printf("PASS: buffer drained -> nothing more\n");
	else { printf("FAIL: buffer drained -> got extra byte 0x%02X\n", b); failures++; }

	/*  4. ランニングステータス相当の連続バイト列 */
	{
		char pktbuf[256];
		MIDIPacketList *pl = (MIDIPacketList *)pktbuf;
		MIDIPacket *p = MIDIPacketListInit(pl);
		p = MIDIPacketListAdd(pl, sizeof(pktbuf), p, 0, 7, stream);
		MIDIReceived(src, pl);
	}
	for (i = 0; i < 7; i++) {
		b = get_byte_with_timeout(2000);
		if (b != stream[i]) {
			printf("FAIL: stream byte %d: got %d want %d\n", i, b, stream[i]);
			failures++;
			break;
		}
	}
	if (i == 7)
		printf("PASS: 7 consecutive bytes received in order\n");

	/*  5. available() がデータ有りで 1 になるか */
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
			if (coremidi_input_available()) { ok = 1; break; }
			usleep(1000);
		}
		CHECK(ok, "available() becomes 1 when data arrives");
	}
	while (coremidi_input_get_byte() >= 0) {}  /* drain */

	/*  6. スルー (md_put -> 内蔵シンセ) の状態機械が落ちないこと */
	coremidi_synth_put_byte((char)0x90);
	coremidi_synth_put_byte(0x40);
	coremidi_synth_put_byte(0x7F);
	coremidi_synth_put_byte(0x40);   /* running status */
	coremidi_synth_put_byte(0x00);
	coremidi_synth_put_byte((char)0xF0);  /* sysex */
	coremidi_synth_put_byte(0x7E);
	coremidi_synth_put_byte((char)0xF7);
	coremidi_synth_put_byte((char)0xF8);  /* clock: ignored */
	printf("PASS: synth thru state machine exercised (no crash)\n");

	MIDIEndpointDispose(src);
	MIDIClientDispose(client);

	}

	printf("---\n%s\n", failures == 0 ? "ALL TESTS PASSED" : "SOME TESTS FAILED");
	return failures == 0 ? 0 : 1;
}
