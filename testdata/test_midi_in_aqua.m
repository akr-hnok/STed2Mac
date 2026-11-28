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

/*  update_rcd_clock の参照を解決するためのダミー (入力テストでは未使用)  */
struct RCD_HEAD *rcd = 0;

extern int  get_midi_data(void);
extern int  is_midi_in(void);
extern void put_midi_data(char);
extern int  coremidi_input_source_count(void);
extern void coremidi_mix_out(char *);

/*  Stubs for the player engine (not exercised by this test)  */
int    rcpplayer_init(unsigned char *data_ptr, long data_length) { return 0; }
int    rcpplayer_next_midi_event(long *step, unsigned char **ptr, int *length, int *port) { return 0; }
double rcpplayer_step_to_microseconds(long step) { return 0; }
int    rcpplayer_timebase(void) { return 0; }
long   rcpplayer_current_tempo_us(void) { return 500000; }
long   rcpplayer_step_at_microseconds(double us, int timebase) { return 0; }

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

/*  環境に他の MIDI ソース (実鍵盤等) がいるとバッファに混ざるので、
    期待するバイト列が順序通り現れるまで読み進める  */
static int
wait_sequence(const unsigned char *seq, int n, int timeout_ms)
{
	int match = 0, i;
	for (i = 0; i < timeout_ms / 5 && match < n; i++) {
		int b = get_midi_data();
		if (b < 0) { usleep(5000); continue; }
		if (b == seq[match]) match++;
		else match = (b == seq[0]) ? 1 : 0;
	}
	return (match == n) ? 0 : -1;
}

int
main(void)
{
	MIDIClientRef client;
	MIDIEndpointRef src;
	unsigned char noteon[3] = {0x91, 0x3C, 0x64};
	int i, b;

	@autoreleasepool {

	/*  環境の他ソースからの混入を避けるため最初に排水 */
	usleep(100000);
	while (get_midi_data() >= 0) {}

	/*  1. データが無い状態 */
	CHECK(get_midi_data() == -1, "no data -> get_midi_data()=-1");

	/*  2. 仮想キーボードを作成 (CoreMIDI の通知で自動的に接続されるはず) */
	{
		int base_count = coremidi_input_source_count();  /* 実鍵盤等が既にいる場合がある */
		MIDIClientCreate(CFSTR("STed2AquaPathTest"), NULL, NULL, &client);
		MIDISourceCreate(client, CFSTR("STed2 Test Keyboard 2"), &src);

	/*  ホットプラグ通知は作成スレッドのランループに届く。
	    通知 → 自動接続が完了するまでランループを回して待つ
	    (実アプリでは NSApplication のイベントループがこれに相当) */
	{
		int connected = 0;
		for (i = 0; i < 40; i++) {
			[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
			if (coremidi_input_source_count() > base_count) { connected = 1; break; }
		}
		CHECK(connected, "hotplug notify auto-connects the new source");
	}
	}

	/*  接続直後の最初の配送は CoreMIDI 内部の準備で落ちることがあるので、
	    ウォームアップとして Active Sensing (0xFE) を1バイト送って排水する */
	{
		char pktbuf[256];
		MIDIPacketList *pl = (MIDIPacketList *)pktbuf;
		MIDIPacket *p = MIDIPacketListInit(pl);
		unsigned char warmup = 0xFE;
		p = MIDIPacketListAdd(pl, sizeof(pktbuf), p, 0, 1, &warmup);
		MIDIReceived(src, pl);
	}
	/*  初回配送は遅れることがあるので、着信を待ってから排水する */
	get_byte_with_timeout(2000);
	while (get_midi_data() >= 0) {}

	/*  3. ノートオン ch.2 を注入 */
	{
		char pktbuf[256];
		MIDIPacketList *pl = (MIDIPacketList *)pktbuf;
		MIDIPacket *p = MIDIPacketListInit(pl);
		p = MIDIPacketListAdd(pl, sizeof(pktbuf), p, 0, 3, noteon);
		MIDIReceived(src, pl);
	}

	CHECK(wait_sequence(noteon, 3, 3000) == 0,
	      "note-on 0x91 0x3C 0x64 received in order");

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

	/*  5. put_midi_data (MIDI thru) が落ちないこと */
	put_midi_data((char)0x90);
	put_midi_data(0x40);
	put_midi_data(0x7F);
	put_midi_data(0x40);
	put_midi_data(0x00);
	printf("PASS: put_midi_data thru exercised (no crash)\n");

	/*  6. coremidi_mix_out (RCD mix_out protocol) が落ちないこと */
	{
		char note[4]  = { (char)0x90, 0x40, 0x7F, (char)0xff };
		char pc[3]    = { (char)0xC0, 0x05, (char)0xff };
		char syx[8]   = { (char)0xF0, 0x7E, 0x7F, 0x09, 0x01, (char)0xF7, (char)0xff, 0 };
		char syxnf[6] = { (char)0xF0, 0x7E, 0x7F, 0x09, 0x01, (char)0xff };  /* F7 無し */
		char bad[3]   = { 0x40, 0x00, (char)0xff };  /* ステータス無し */
		coremidi_mix_out(note);
		coremidi_mix_out(pc);
		coremidi_mix_out(syx);
		coremidi_mix_out(syxnf);
		coremidi_mix_out(bad);
		coremidi_mix_out(NULL);
		printf("PASS: coremidi_mix_out exercised (note/PC/sysex/bad input, no crash)\n");
	}

	MIDIEndpointDispose(src);
	MIDIClientDispose(client);

	}

	printf("---\n%s\n", failures == 0 ? "ALL TESTS PASSED" : "SOME TESTS FAILED");
	return failures == 0 ? 0 : 1;
}
