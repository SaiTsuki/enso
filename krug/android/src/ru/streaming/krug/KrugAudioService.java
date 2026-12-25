// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
package ru.streaming.krug;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.media.MediaPlayer;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;

import org.json.JSONArray;
import org.json.JSONObject;

/**
 * Сервис воспроизведения: играет очередь сам, без главного цикла движка.
 * Держит процесс на плаву в фоне, показывает кнопки в шторке, слушает медиасессию.
 */
public class KrugAudioService extends Service {
	static final String ACTION_PLAY = "ru.streaming.krug.PLAY";
	static final String ACTION_PAUSE = "ru.streaming.krug.PAUSE";
	static final String ACTION_RESUME = "ru.streaming.krug.RESUME";
	static final String ACTION_TOGGLE = "ru.streaming.krug.TOGGLE";
	static final String ACTION_NEXT = "ru.streaming.krug.NEXT";
	static final String ACTION_PREV = "ru.streaming.krug.PREV";
	static final String ACTION_SEEK = "ru.streaming.krug.SEEK";
	static final String ACTION_STOP = "ru.streaming.krug.STOP";
	static final String ACTION_JUMP = "ru.streaming.krug.JUMP";
	static final String ACTION_REORDER = "ru.streaming.krug.REORDER";
	static final String ACTION_OPTIONS = "ru.streaming.krug.OPTIONS";
	static final String ACTION_SHUFFLE = "ru.streaming.krug.SHUFFLE";
	static final String ACTION_REPEAT = "ru.streaming.krug.REPEAT";
	static final String EXTRA_QUEUE = "queue";
	static final String EXTRA_INDEX = "index";
	static final String EXTRA_POS = "pos";
	static final String EXTRA_OPTIONS = "options";

	private static final int NOTIFICATION_ID = 7101;
	private static final String CHANNEL_ID = "krug_playback";
	private static final long PAUSE_TIMEOUT_MS = 5 * 60 * 1000L;
	private static final int TICK_MS = 1000;

	private static volatile KrugAudioService instance;

	private MediaPlayer player;
	private MediaSession session;
	private PowerManager.WakeLock wakeLock;
	private final Handler handler = new Handler(Looper.getMainLooper());
	private JSONArray queue = new JSONArray();
	private int index = -1;
	private String state = "stopped";      // stopped | loading | playing | paused | error
	private int duration;
	private int serial;                    // номер запуска трека — по нему ведётся учёт
	private int listened;                  // миллисекунд прослушано с запуска трека
	private int lastTickPos;
	private boolean prepared;
	private boolean resumeAfterFocus;
	private boolean pendingPause;               // пауза, нажатая во время подготовки трека
	private boolean noisyRegistered;
	private Object focusRequest;
	private int errorsInRow;
	private boolean shuffle;                 // очередь перемешивает приложение; сервис мешает сам только на новом круге
	private int repeat;                      // 0 — без повтора, 1 — всю очередь, 2 — один трек
	private int qver;                        // меняется, когда сервис сам меняет порядок очереди
	private int sleepUntil;                  // elapsedRealtime, когда таймер сна остановит звук; 0 — выключен

	private final Runnable sleeper = new Runnable() {
		@Override
		public void run() {
			sleepUntil = 0;
			if (player != null) {
				stopPlayback();
			}
		}
	};

	private final AudioManager.OnAudioFocusChangeListener focusListener = new AudioManager.OnAudioFocusChangeListener() {
		@Override
		public void onAudioFocusChange(int change) {
			switch (change) {
				case AudioManager.AUDIOFOCUS_LOSS:
					resumeAfterFocus = false;
					pause();
					break;
				case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT:
					resumeAfterFocus = isPlaying();
					pause();
					break;
				case AudioManager.AUDIOFOCUS_GAIN:
					if (resumeAfterFocus) {
						resumeAfterFocus = false;
						resume();
					}
					break;
				default:
					break;
			}
		}
	};

	private final BroadcastReceiver noisyReceiver = new BroadcastReceiver() {
		@Override
		public void onReceive(Context context, Intent intent) {
			if (AudioManager.ACTION_AUDIO_BECOMING_NOISY.equals(intent.getAction())) {
				pause();
			}
		}
	};

	private final Runnable ticker = new Runnable() {
		@Override
		public void run() {
			tick();
		}
	};

	private final Runnable pauser = new Runnable() {
		@Override
		public void run() {
			if ("paused".equals(state)) {
				stopPlayback();
			}
		}
	};

	static String actionByName(String name) {
		if (name == null) {
			return null;
		}
		switch (name) {
			case "pause":
				return ACTION_PAUSE;
			case "resume":
				return ACTION_RESUME;
			case "toggle":
				return ACTION_TOGGLE;
			case "next":
				return ACTION_NEXT;
			case "prev":
				return ACTION_PREV;
			case "seek":
				return ACTION_SEEK;
			case "stop":
				return ACTION_STOP;
			case "jump":
				return ACTION_JUMP;
			default:
				return null;
		}
	}

	static String queueJson() {
		KrugAudioService service = instance;
		return service == null ? null : service.queue.toString();
	}

	static String snapshot() {
		KrugAudioService service = instance;
		return service == null ? null : service.stateJson();
	}

	@Override
	public void onCreate() {
		super.onCreate();
		instance = this;
		createChannel();
		wakeLock = ((PowerManager) getSystemService(POWER_SERVICE)).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "krug:playback");
		session = new MediaSession(this, "krug");
		session.setCallback(new MediaSession.Callback() {
			@Override
			public void onPlay() {
				resume();
			}

			@Override
			public void onPause() {
				pause();
			}

			@Override
			public void onSkipToNext() {
				next();
			}

			@Override
			public void onSkipToPrevious() {
				prev();
			}

			@Override
			public void onSeekTo(long pos) {
				seek((int) pos);
			}

			@Override
			public void onStop() {
				stopPlayback();
			}
		});
		session.setActive(true);
	}

	@Override
	public int onStartCommand(Intent intent, int flags, int startId) {
		if (intent == null) {
			return START_NOT_STICKY;
		}
		String action = intent.getAction();
		if (ACTION_PLAY.equals(action)) {
			startQueue(intent);
		} else if (ACTION_STOP.equals(action)) {
			stopPlayback();
		} else if (ACTION_OPTIONS.equals(action)) {
			applyOptions(intent.getStringExtra(EXTRA_OPTIONS));
		} else if (ACTION_REORDER.equals(action)) {
			reorder(intent);
		} else if (ACTION_SHUFFLE.equals(action)) {
			// порядок очереди держит приложение: оно узнаёт из события и пришлёт новый порядок
			shuffle = !shuffle;
			emitState();
		} else if (ACTION_REPEAT.equals(action)) {
			repeat = (repeat + 1) % 3;
			emitState();
		} else if (player == null) {
			// очередь ещё не запускали: незачем держать сервис
			stopSelf();
		} else if (ACTION_PAUSE.equals(action)) {
			pause();
		} else if (ACTION_RESUME.equals(action)) {
			resume();
		} else if (ACTION_TOGGLE.equals(action)) {
			toggle();
		} else if (ACTION_NEXT.equals(action)) {
			next();
		} else if (ACTION_PREV.equals(action)) {
			prev();
		} else if (ACTION_SEEK.equals(action)) {
			seek(intent.getIntExtra(EXTRA_POS, 0));
		} else if (ACTION_JUMP.equals(action)) {
			if (intent.getIntExtra(EXTRA_INDEX, -1) != index) {
				open(intent.getIntExtra(EXTRA_INDEX, index));
			}
		}
		return START_NOT_STICKY;
	}

	/** Параметры от приложения: {"shuffle": bool, "repeat": 0|1|2, "sleep": минуты, 0 — выключен}. */
	private void applyOptions(String json) {
		if (json == null) {
			return;
		}
		try {
			JSONObject opt = new JSONObject(json);
			shuffle = opt.optBoolean("shuffle", shuffle);
			repeat = Math.max(0, Math.min(2, opt.optInt("repeat", repeat)));
			if (opt.has("sleep")) {
				setSleep(opt.optInt("sleep", 0));
			}
		} catch (Exception ignored) {
		}
	}

	private void setSleep(int minutes) {
		handler.removeCallbacks(sleeper);
		sleepUntil = 0;
		if (minutes > 0) {
			sleepUntil = (int) (android.os.SystemClock.elapsedRealtime() + minutes * 60000L);
			handler.postDelayed(sleeper, minutes * 60000L);
		}
	}

	/** Та же очередь в другом порядке: текущий трек не перезапускается, если остался на месте нового указателя. */
	private void reorder(Intent intent) {
		JSONArray mixed;
		int at = intent.getIntExtra(EXTRA_INDEX, -1);
		try {
			mixed = new JSONArray(intent.getStringExtra(EXTRA_QUEUE));
		} catch (Exception e) {
			return;
		}
		if (player == null) {
			// сервис ещё не играл: очередь просто запускается с нужного места
			queue = mixed;
			if (queue.length() == 0) {
				stopSelf();
				return;
			}
			startForegroundSafely();
			errorsInRow = 0;
			open(at);
			return;
		}
		JSONObject before = queue.optJSONObject(index);
		JSONObject after = mixed.optJSONObject(at);
		String was = before == null ? "" : before.optString("path", "");
		String now = after == null ? "" : after.optString("path", "");
		queue = mixed;
		if (player != null && prepared && !was.isEmpty() && was.equals(now)) {
			index = at;
			emitState();
			updateMedia();
			updateNotification();
		} else {
			startForegroundSafely();
			errorsInRow = 0;
			open(at);
		}
	}

	/** Новый круг с перемешиванием: порядок берём новый, только что сыгравший трек не первый. */
	private void reshuffle() {
		JSONArray mixed = new JSONArray();
		int count = queue.length();
		int skip = index;
		java.util.ArrayList<Integer> rest = new java.util.ArrayList<>();
		for (int i = 0; i < count; i++) {
			if (i != skip) {
				rest.add(i);
			}
		}
		java.util.Collections.shuffle(rest);
		for (int i : rest) {
			mixed.put(queue.opt(i));
		}
		if (skip >= 0 && skip < count) {
			mixed.put(queue.opt(skip));
		}
		queue = mixed;
		index = 0;
		qver++;
	}

	@Override
	public IBinder onBind(Intent intent) {
		return null;
	}

	@Override
	public void onDestroy() {
		releasePlayer();
		handler.removeCallbacksAndMessages(null);
		if (session != null) {
			session.release();
			session = null;
		}
		releaseWakeLock();
		instance = null;
		super.onDestroy();
	}

	// ---- очередь ----

	private void startQueue(Intent intent) {
		handler.removeCallbacks(pauser);
		try {
			queue = new JSONArray(intent.getStringExtra(EXTRA_QUEUE));
		} catch (Exception e) {
			queue = new JSONArray();
		}
		startForegroundSafely();
		errorsInRow = 0;
		open(intent.getIntExtra(EXTRA_INDEX, 0));
	}

	private void open(int at) {
		if (serial > 0) {
			// финальное состояние прошлого трека: в фоне события копятся и доходят при возврате
			emitState();
		}
		releasePlayer();
		if (queue.length() == 0) {
			stopPlayback();
			return;
		}
		index = ((at % queue.length()) + queue.length()) % queue.length();
		listened = 0;
		lastTickPos = 0;
		pendingPause = false;
		serial++;
		state = "loading";
		duration = 0;
		emitState();
		JSONObject item = queue.optJSONObject(index);
		String path = item == null ? "" : item.optString("path", "");
		try {
			player = new MediaPlayer();
			player.setAudioStreamType(AudioManager.STREAM_MUSIC);
			player.setDataSource(path);
			player.setOnPreparedListener(new MediaPlayer.OnPreparedListener() {
				@Override
				public void onPrepared(MediaPlayer mp) {
					prepared = true;
					duration = mp.getDuration();
					errorsInRow = 0;
					startPlaying();
				}
			});
			player.setOnCompletionListener(new MediaPlayer.OnCompletionListener() {
				@Override
				public void onCompletion(MediaPlayer mp) {
					advance(true);
				}
			});
			player.setOnErrorListener(new MediaPlayer.OnErrorListener() {
				@Override
				public boolean onError(MediaPlayer mp, int what, int extra) {
					state = "error";
					emitState();
					errorsInRow++;
					if (errorsInRow >= queue.length()) {
						stopPlayback();
					} else {
						next();
					}
					return true;
				}
			});
			player.prepareAsync();
		} catch (Exception e) {
			state = "error";
			emitState();
			errorsInRow++;
			if (errorsInRow >= queue.length()) {
				stopPlayback();
			} else {
				handler.postDelayed(new Runnable() {
					@Override
					public void run() {
						next();
					}
				}, 50);
			}
		}
		updateMedia();
		updateNotification();
	}

	private void startPlaying() {
		if (player == null || !prepared) {
			return;
		}
		if (pendingPause) {
			// паузу нажали, пока трек готовился: готов, но не запущен
			pendingPause = false;
			state = "paused";
			handler.removeCallbacks(pauser);
			handler.postDelayed(pauser, PAUSE_TIMEOUT_MS);
			emitState();
			updateMedia();
			updateNotification();
			return;
		}
		handler.removeCallbacks(pauser);
		requestFocus();
		lastTickPos = player.getCurrentPosition();
		player.start();
		state = "playing";
		acquireWakeLock();
		registerNoisy();
		handler.removeCallbacks(ticker);
		handler.postDelayed(ticker, TICK_MS);
		emitState();
		updateMedia();
		updateNotification();
	}

	private void pause() {
		if (player == null) {
			return;
		}
		if ("loading".equals(state)) {
			pendingPause = true;
			return;
		}
		if (!isPlaying()) {
			return;
		}
		player.pause();
		state = "paused";
		abandonFocus();
		releaseWakeLock();
		unregisterNoisy();
		handler.removeCallbacks(ticker);
		handler.removeCallbacks(pauser);
		handler.postDelayed(pauser, PAUSE_TIMEOUT_MS);
		emitState();
		updateMedia();
		updateNotification();
	}

	private void resume() {
		if (player == null || !prepared) {
			return;
		}
		startPlaying();
	}

	private void toggle() {
		if (isPlaying()) {
			pause();
		} else {
			resume();
		}
	}

	private void next() {
		advance(false);
	}

	/** completed — трек доиграл сам: тогда действует повтор одного трека. */
	private void advance(boolean completed) {
		if (queue.length() == 0) {
			stopPlayback();
			return;
		}
		if (completed && repeat == 2 && player != null && prepared) {
			lastTickPos = 0;
			player.seekTo(0);
			startPlaying();
			return;
		}
		if (index + 1 >= queue.length()) {
			if (repeat != 1) {
				// очередь доиграна: останавливаемся, а не крутим её по кругу
				stopPlayback();
				return;
			}
			if (shuffle) {
				reshuffle();
			}
			open(0);
			return;
		}
		open(index + 1);
	}

	private void prev() {
		if (queue.length() == 0) {
			return;
		}
		if (position() > 4000) {
			seek(0);
		} else {
			open(index - 1);
		}
	}

	private void seek(int pos) {
		if (player == null || !prepared) {
			return;
		}
		player.seekTo(Math.max(0, Math.min(pos, duration)));
		lastTickPos = pos;
		emitState();
		updateMedia();
	}

	private void stopPlayback() {
		if (player != null) {
			// последний снимок трека — с полным временем прослушивания
			emitState();
		}
		handler.removeCallbacks(ticker);
		handler.removeCallbacks(pauser);
		releasePlayer();
		abandonFocus();
		releaseWakeLock();
		unregisterNoisy();
		pendingPause = false;
		// состояние меняем до события: иначе приложение не узнаёт, что сервис остановился
		state = "stopped";
		emitState();
		if (session != null) {
			session.setActive(false);
			session.setActive(true);
		}
		stopForeground(true);
		stopSelf();
	}

	// ---- учёт времени и события ----

	private boolean isPlaying() {
		return "playing".equals(state);
	}

	private int position() {
		if (player == null || !prepared) {
			return 0;
		}
		try {
			return player.getCurrentPosition();
		} catch (IllegalStateException e) {
			return 0;
		}
	}

	private void tick() {
		if (isPlaying() && player != null) {
			int pos = position();
			// перемотка назад или сбой дают отрицательный или огромный скачок — не считать
			if (pos > lastTickPos && pos - lastTickPos < 5000) {
				listened += pos - lastTickPos;
			}
			lastTickPos = pos;
			handler.postDelayed(ticker, TICK_MS);
			if (KrugAudioPlugin.foreground) {
				emitState();
			}
		}
	}

	private String stateJson() {
		JSONObject json = new JSONObject();
		try {
			json.put("state", state);
			json.put("index", index);
			json.put("pos", position());
			json.put("dur", duration);
			json.put("serial", serial);
			json.put("listened", listened);
			json.put("shuffle", shuffle);
			json.put("repeat", repeat);
			json.put("qver", qver);
			json.put("sleep", sleepUntil == 0 ? 0 : Math.max(0, sleepUntil - (int) android.os.SystemClock.elapsedRealtime()));
		} catch (Exception ignored) {
		}
		return json.toString();
	}

	private void emitState() {
		KrugAudioPlugin plugin = KrugAudioPlugin.instance;
		if (plugin != null) {
			plugin.emit(stateJson());
		}
	}

	// ---- звук: фокус и наушники ----

	private void requestFocus() {
		AudioManager manager = (AudioManager) getSystemService(AUDIO_SERVICE);
		if (Build.VERSION.SDK_INT >= 26) {
			focusRequest = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
					.setAudioAttributes(new AudioAttributes.Builder()
							.setUsage(AudioAttributes.USAGE_MEDIA)
							.setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
							.build())
					.setOnAudioFocusChangeListener(focusListener)
					.build();
			manager.requestAudioFocus((AudioFocusRequest) focusRequest);
		} else {
			manager.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN);
		}
	}

	private void abandonFocus() {
		AudioManager manager = (AudioManager) getSystemService(AUDIO_SERVICE);
		if (Build.VERSION.SDK_INT >= 26 && focusRequest != null) {
			manager.abandonAudioFocusRequest((AudioFocusRequest) focusRequest);
			focusRequest = null;
		} else {
			manager.abandonAudioFocus(focusListener);
		}
	}

	private void registerNoisy() {
		if (!noisyRegistered) {
			registerReceiver(noisyReceiver, new IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY));
			noisyRegistered = true;
		}
	}

	private void unregisterNoisy() {
		if (noisyRegistered) {
			try {
				unregisterReceiver(noisyReceiver);
			} catch (IllegalArgumentException ignored) {
			}
			noisyRegistered = false;
		}
	}

	private void acquireWakeLock() {
		try {
			if (!wakeLock.isHeld()) {
				wakeLock.acquire();
			}
		} catch (Exception ignored) {
		}
	}

	private void releaseWakeLock() {
		try {
			if (wakeLock.isHeld()) {
				wakeLock.release();
			}
		} catch (Exception ignored) {
		}
	}

	private void releasePlayer() {
		prepared = false;
		if (player != null) {
			try {
				player.stop();
			} catch (IllegalStateException ignored) {
			}
			player.release();
			player = null;
		}
	}

	// ---- шторка и медиасессия ----

	private void createChannel() {
		if (Build.VERSION.SDK_INT < 26) {
			return;
		}
		NotificationChannel channel = new NotificationChannel(CHANNEL_ID, "Воспроизведение", NotificationManager.IMPORTANCE_LOW);
		channel.setDescription("Управление воспроизведением");
		((NotificationManager) getSystemService(NOTIFICATION_SERVICE)).createNotificationChannel(channel);
	}

	private void startForegroundSafely() {
		Notification notification = buildNotification();
		if (Build.VERSION.SDK_INT >= 29) {
			startForeground(NOTIFICATION_ID, notification, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
		} else {
			startForeground(NOTIFICATION_ID, notification);
		}
	}

	private PendingIntent serviceIntent(String action, int code) {
		Intent intent = new Intent(this, KrugAudioService.class).setAction(action);
		return PendingIntent.getService(this, code, intent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
	}

	private Notification buildNotification() {
		JSONObject item = queue.optJSONObject(index);
		String title = item == null ? "" : item.optString("title", "");
		String artist = item == null ? "" : item.optString("artist", "");
		Notification.Builder builder = Build.VERSION.SDK_INT >= 26
				? new Notification.Builder(this, CHANNEL_ID)
				: new Notification.Builder(this);
		Intent open = getPackageManager().getLaunchIntentForPackage(getPackageName());
		if (open != null) {
			builder.setContentIntent(PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
		}
		builder.setSmallIcon(android.R.drawable.ic_media_play)
				.setContentTitle(title)
				.setContentText(artist)
				.setSubText("Круг")
				.setVisibility(Notification.VISIBILITY_PUBLIC)
				.setOnlyAlertOnce(true)
				.setShowWhen(false)
				.setOngoing(isPlaying())
				.addAction(android.R.drawable.ic_media_previous, "Назад", serviceIntent(ACTION_PREV, 1))
				.addAction(isPlaying() ? android.R.drawable.ic_media_pause : android.R.drawable.ic_media_play,
						isPlaying() ? "Пауза" : "Играть", serviceIntent(ACTION_TOGGLE, 2))
				.addAction(android.R.drawable.ic_media_next, "Вперёд", serviceIntent(ACTION_NEXT, 3))
				.addAction(shuffle ? android.R.drawable.ic_menu_sort_by_size : android.R.drawable.ic_menu_view,
						shuffle ? "Перемешано" : "По порядку", serviceIntent(ACTION_SHUFFLE, 4))
				.addAction(repeat == 0 ? android.R.drawable.ic_popup_reminder : android.R.drawable.ic_media_ff,
						new String[]{"Без повтора", "Повторять всё", "Повтор трека"}[repeat], serviceIntent(ACTION_REPEAT, 5))
				.setStyle(new Notification.MediaStyle()
						.setMediaSession(session == null ? null : session.getSessionToken())
						.setShowActionsInCompactView(0, 1, 2));
		return builder.build();
	}

	private void updateNotification() {
		try {
			((NotificationManager) getSystemService(NOTIFICATION_SERVICE)).notify(NOTIFICATION_ID, buildNotification());
		} catch (Exception ignored) {
		}
	}

	private void updateMedia() {
		if (session == null) {
			return;
		}
		JSONObject item = queue.optJSONObject(index);
		try {
			session.setMetadata(new android.media.MediaMetadata.Builder()
					.putString(android.media.MediaMetadata.METADATA_KEY_TITLE, item == null ? "" : item.optString("title", ""))
					.putString(android.media.MediaMetadata.METADATA_KEY_ARTIST, item == null ? "" : item.optString("artist", ""))
					.putLong(android.media.MediaMetadata.METADATA_KEY_DURATION, duration)
					.build());
		} catch (Exception ignored) {
		}
		long actions = PlaybackState.ACTION_PLAY | PlaybackState.ACTION_PAUSE | PlaybackState.ACTION_PLAY_PAUSE
				| PlaybackState.ACTION_SKIP_TO_NEXT | PlaybackState.ACTION_SKIP_TO_PREVIOUS | PlaybackState.ACTION_SEEK_TO;
		int code = isPlaying() ? PlaybackState.STATE_PLAYING : ("paused".equals(state) ? PlaybackState.STATE_PAUSED : PlaybackState.STATE_BUFFERING);
		try {
			session.setPlaybackState(new PlaybackState.Builder()
					.setActions(actions)
					.setState(code, position(), isPlaying() ? 1.0f : 0.0f)
					.build());
		} catch (Exception ignored) {
		}
	}
}
