/* test_rcd_clock.m

   録音用 RCD クロック駆動 (Nov.29.2026 修正) の検証ハーネス。

   X68000 の RCD デーモン相当として、再生エンジンが
   rcd->stepcount / rcd->panel_tempo をホストクロックから駆動すること、
   およびフリーラン (録音) モードではイベントが尽きた後も
   カウントが進み続けることを確認する。
*/

#import <Foundation/Foundation.h>
#import <CoreMIDI/CoreMIDI.h>
#import <unistd.h>

#include "rcddef.h"

struct RCD_HEAD *rcd;

extern void play_coremidi_rcpplayer(char *rcp_data_ptr, int data_length);
extern void stop_coremidi_rcpplayer(void);
extern void set_coremidi_rcpplayer_freerun(int on, int timebase);
extern int  is_coremidi_playing(void);

static int failures = 0;

#define CHECK(cond, msg) do { \
  if (cond) { printf("PASS: %s\n", msg); } \
  else { printf("FAIL: %s\n", msg); failures++; } \
} while (0)

int
main(void)
{
	static unsigned char dummy[1024];
	int s1, s2, s3;

	@autoreleasepool {

	rcd = (struct RCD_HEAD *)calloc(1, sizeof(struct RCD_HEAD));
	rcd->bar[0] = 5;   /* 非負値 = 変換済み、の状態を再現 */
	rcd->step[0] = 3;

	/*  1. フリーラン OFF (従来動作): 空データではクロックは進まない */
	set_coremidi_rcpplayer_freerun(0, 0);
	rcd->stepcount = 0;
	rcd->panel_tempo = 0;
	play_coremidi_rcpplayer((char *)dummy, 0);
	usleep(500000);  /* 0.5 sec */
	stop_coremidi_rcpplayer();
	CHECK(rcd->stepcount == 0, "freerun off: stepcount stays 0 (legacy behavior)");

	/*  2. フリーラン ON (録音モード): 空データでもクロックが進む
	       120 BPM (500000 us/qn), timebase 48 -> 96 steps/sec  */
	set_coremidi_rcpplayer_freerun(1, 48);
	rcd->stepcount = 0;
	play_coremidi_rcpplayer((char *)dummy, 0);
	usleep(500000);
	s1 = rcd->stepcount;
	usleep(500000);
	s2 = rcd->stepcount;
	printf("stepcount after 0.5s: %d, after 1.0s: %d\n", s1, s2);
	CHECK(s1 >= 30 && s1 <= 70, "freerun: ~48 steps after 0.5s (+/-40%)");
	CHECK(s2 >= 75 && s2 <= 120, "freerun: ~96 steps after 1.0s (+/-25%)");
	CHECK(rcd->panel_tempo == 120, "freerun: panel_tempo = 120");
	CHECK(rcd->bar[0] < 0 && rcd->step[0] < 0,
	      "freerun: bar/step marked dirty (negative) for MeasureConversion");

	/*  3. さらに進み続けるか (イベント枯渇後も停止しない) */
	usleep(500000);
	s3 = rcd->stepcount;
	printf("stepcount after 1.5s: %d\n", s3);
	CHECK(s3 > s2, "freerun: keeps counting after events exhausted");

	/*  4. 停止できるか */
	stop_coremidi_rcpplayer();
	CHECK(is_coremidi_playing() == 0, "freerun: stops cleanly on request");

	free(rcd);

	}

	printf("---\n%s\n", failures == 0 ? "ALL TESTS PASSED" : "SOME TESTS FAILED");
	return failures == 0 ? 0 : 1;
}
