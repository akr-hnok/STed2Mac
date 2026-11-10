/* test_midi_in.c

   MIDI入力パス (sted2/sub/midi_in.c) の検証ハーネス。

   macOS には X68000 時代の MIDI シリアルポート /dev ノードが存在しないため、
   posix_openpt() 系の openpty() で作った擬似端末 (pty) のスレーブ側パスを
   midi_port_name に設定し、マスター側から MIDI バイト列を書き込んで
   get_midi_data() / is_midi_in() / put_midi_data() が正しく動くか確認する。

   これは USB シリアル MIDI インターフェース (/dev/cu.usbserial-*) を
   使った場合と同じコードパスを通る。

   注意: midi_in.c の ismididevopened は「一度失敗すると latch される」
   仕様なので、空ポート名のテストは fork した子プロセスで行う。
*/

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <util.h>   /* openpty */
#include <termios.h>
#include <sys/wait.h>

/* sted.h 由来の extern (本来は rcdcheck.c が定義) */
char midi_port_name[1024];

extern int  open_midi_port( char * );
extern void close_midi_port( void );
extern int  get_midi_data( void );
extern int  is_midi_in( void );
extern void put_midi_data( char );

static int failures = 0;

#define CHECK(cond, msg) do { \
  if (cond) { printf("PASS: %s\n", msg); } \
  else { printf("FAIL: %s\n", msg); failures++; } \
} while (0)

int main( void ) {
  int master, slave;
  char slave_name[128];
  unsigned char wbuf[16];
  int i, a;

  /* 1. ポート名が空のとき: 入力は一切来ない (Aqua 版のデフォルト状態)
        失敗が latch されるので子プロセスで検証する */
  {
    pid_t pid = fork();
    if ( pid == 0 ) {
      int r = 0;
      midi_port_name[0] = 0;
      if ( get_midi_data() != -1 ) r = 1;
      if ( is_midi_in()   != 0  ) r = 1;
      /* 失敗 latch の確認: この後に有効な名前を指しても開けないはず */
      _exit(r);
    }
    int st = 0;
    waitpid(pid, &st, 0);
    CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 0,
          "empty port name -> get_midi_data=-1, is_midi_in=0 (child proc)");
  }

  /* 2. 擬似シリアルポートを用意 */
  if ( openpty(&master, &slave, slave_name, NULL, NULL) != 0 ) {
    perror("openpty");
    return 1;
  }
  strncpy(midi_port_name, slave_name, sizeof(midi_port_name)-1);
  printf("pty slave: %s\n", slave_name);

  /* pty はデフォルトで canonical (行編集) モードなので raw モードにする。
     実機では stty -f /dev/cu.xxx raw 38400 等の事前設定に相当。
     (midi_in.c 自身は termios を一切設定しない点に注意) */
  {
    struct termios tio;
    if ( tcgetattr(slave, &tio) == 0 ) {
      cfmakeraw(&tio);
      tcsetattr(slave, TCSANOW, &tio);
    }
  }

  /* 明示的にオープン */
  a = open_midi_port(midi_port_name);
  CHECK(a == 0, "open_midi_port on pty succeeds");

  /* 3. データが無い状態では -1 / 0 */
  a = get_midi_data();
  CHECK(a == -1, "no data -> get_midi_data returns -1");
  CHECK(is_midi_in() == 0, "no data -> is_midi_in returns 0");

  /* 4. ノートオン 0x90 0x40 0x7F をマスター側から注入 */
  wbuf[0] = 0x90; wbuf[1] = 0x40; wbuf[2] = 0x7F;
  if ( write(master, wbuf, 3) != 3 ) { perror("write"); return 1; }

  CHECK(is_midi_in() == 1, "data present -> is_midi_in returns 1");
  a = get_midi_data(); CHECK(a == 0x90, "byte 1 = 0x90 (note on)");
  a = get_midi_data(); CHECK(a == 0x40, "byte 2 = 0x40 (note 64)");
  a = get_midi_data(); CHECK(a == 0x7F, "byte 3 = 0x7F (velocity 127)");
  a = get_midi_data(); CHECK(a == -1,  "buffer drained -> -1 again");

  /* 5. ランニングステータス相当の連続バイト */
  wbuf[0] = 0x80; wbuf[1] = 0x40; wbuf[2] = 0x00;
  wbuf[3] = 0x41; wbuf[4] = 0x00; wbuf[5] = 0x42; wbuf[6] = 0x00;
  write(master, wbuf, 7);
  for ( i = 0; i < 7; i++ ) {
    a = get_midi_data();
    if ( a != wbuf[i] ) { printf("FAIL: running byte %d: got %d want %d\n", i, a, wbuf[i]); failures++; break; }
  }
  if ( i == 7 ) printf("PASS: 7 consecutive bytes received in order\n");

  /* 6. put_midi_data: スレーブへ書いたバイトがマスターから読めるか */
  put_midi_data( (char)0xF8 );  /* MIDI clock */
  put_midi_data( (char)0xB0 );  put_midi_data( (char)0x7B ); put_midi_data( (char)0x00 );
  usleep(10000);
  {
    unsigned char obuf[3];
    int n = (int)read(master, obuf, 3);
    CHECK(n == 3 && obuf[0] == 0xF8 && obuf[1] == 0xB0 && obuf[2] == 0x7B,
          "put_midi_data writes back through the port");
  }

  /* 7. 失敗 latch の仕様確認: close 後、フラグはリセットされない
        (ismididevopened>0 のままなので select は閉じた fd を引く) */
  close_midi_port();
  a = open_midi_port(midi_port_name);
  CHECK(a == 1, "after close, open_midi_port refuses to reopen (latched design)");

  printf("---\n%s\n", failures == 0 ? "ALL TESTS PASSED" : "SOME TESTS FAILED");
  return failures == 0 ? 0 : 1;
}
