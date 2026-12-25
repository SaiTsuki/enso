// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
package ru.streaming.krug;

import android.Manifest;
import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.PowerManager;
import android.view.View;
import android.view.WindowManager;

import org.godotengine.godot.Godot;
import org.godotengine.godot.plugin.GodotPlugin;
import org.godotengine.godot.plugin.SignalInfo;
import org.godotengine.godot.plugin.UsedByGodot;

import java.util.HashSet;
import java.util.Set;

/**
 * Мост между Godot и сервисом воспроизведения.
 * Сам звук играет сервис KrugAudioService, чтобы очередь не останавливалась в фоне.
 */
public class KrugAudioPlugin extends GodotPlugin {
	/** Сервис передаёт состояние через этот экземпляр. */
	static volatile KrugAudioPlugin instance;
	/** Приложение на экране: периодические события шлём только тогда. */
	static volatile boolean foreground;

	private final SignalInfo stateSignal = new SignalInfo("krug_state", String.class);
	/** Экран держится, пока идёт обмен: главный цикл движка в фоне останавливается. */
	private boolean keepScreen;
	private PowerManager.WakeLock screenLock;

	public KrugAudioPlugin(Godot godot) {
		super(godot);
	}

	@Override
	public String getPluginName() {
		return "KrugAudio";
	}

	@Override
	public Set<SignalInfo> getPluginSignals() {
		Set<SignalInfo> signals = new HashSet<>();
		signals.add(stateSignal);
		return signals;
	}

	@Override
	public View onMainCreate(Activity activity) {
		instance = this;
		return null;
	}

	@Override
	public void onMainResume() {
		foreground = true;
		applyScreen();
	}

	@Override
	public void onMainPause() {
		foreground = false;
		releaseScreenLock();
	}

	@Override
	public void onMainDestroy() {
		instance = null;
		releaseScreenLock();
	}

	@UsedByGodot
	public String version() {
		return "2";
	}

	/** Запускает очередь: json — массив треков, index — с чего начать. */
	@UsedByGodot
	public void play(String jsonQueue, int index) {
		if (Build.VERSION.SDK_INT >= 33) {
			requestNoticePermission();
		}
		Intent intent = command(KrugAudioService.ACTION_PLAY);
		intent.putExtra(KrugAudioService.EXTRA_QUEUE, jsonQueue);
		intent.putExtra(KrugAudioService.EXTRA_INDEX, index);
		startService(intent);
	}

	/** Команда: pause, resume, toggle, next, prev, seek (с arg в миллисекундах), jump (arg — номер в очереди), stop. */
	@UsedByGodot
	public void cmd(String action, int arg) {
		Intent intent = command(KrugAudioService.actionByName(action));
		if (intent.getAction() == null) {
			return;
		}
		if ("jump".equals(action)) {
			intent.putExtra(KrugAudioService.EXTRA_INDEX, arg);
		} else {
			intent.putExtra(KrugAudioService.EXTRA_POS, arg);
		}
		try {
			getContext().startService(intent);
		} catch (Exception ignored) {
			// сервис ещё не запущен или приложение в фоне — команды просто некуда отправить
		}
	}

	/** Та же очередь в другом порядке; index — где в ней текущий трек. */
	@UsedByGodot
	public void reorder(String jsonQueue, int index) {
		Intent intent = command(KrugAudioService.ACTION_REORDER);
		intent.putExtra(KrugAudioService.EXTRA_QUEUE, jsonQueue);
		intent.putExtra(KrugAudioService.EXTRA_INDEX, index);
		try {
			getContext().startService(intent);
		} catch (Exception ignored) {
		}
	}

	/** Параметры воспроизведения: {"shuffle": bool, "repeat": 0|1|2, "sleep": минуты}. */
	@UsedByGodot
	public void options(String json) {
		Intent intent = command(KrugAudioService.ACTION_OPTIONS);
		intent.putExtra(KrugAudioService.EXTRA_OPTIONS, json);
		try {
			getContext().startService(intent);
		} catch (Exception ignored) {
		}
	}

	/** on = 1 — экран не гаснет, пока идёт обмен с компьютером; 0 — гаснет как обычно. */
	@UsedByGodot
	public void syncMode(int on) {
		keepScreen = on != 0;
		applyScreen();
	}

	/** Свернуть приложение, не прекращая воспроизведение: кнопка «Назад». */
	@UsedByGodot
	public void background() {
		runOnUiThread(new Runnable() {
			@Override
			public void run() {
				Activity activity = getActivity();
				if (activity != null) {
					activity.moveTaskToBack(true);
				}
			}
		});
	}

	/** Очередь сервиса в json, пустая строка — сервис не запущен. */
	@UsedByGodot
	public String queue() {
		String jsonQueue = KrugAudioService.queueJson();
		return jsonQueue == null ? "" : jsonQueue;
	}

	/** Снимок состояния в json, пустая строка — сервис не запущен. */
	@UsedByGodot
	public String state() {
		String snapshot = KrugAudioService.snapshot();
		return snapshot == null ? "" : snapshot;
	}

	private void applyScreen() {
		final boolean keep = keepScreen;
		runOnUiThread(new Runnable() {
			@Override
			public void run() {
				Activity activity = getActivity();
				if (activity == null) {
					return;
				}
				WindowManager.LayoutParams attrs = activity.getWindow().getAttributes();
				if (keep) {
					attrs.flags |= WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON;
				} else {
					attrs.flags &= ~WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON;
				}
				activity.getWindow().setAttributes(attrs);
			}
		});
		if (!keep) {
			releaseScreenLock();
		} else if (foreground) {
			acquireScreenLock();
		}
	}

	/** Страховка к флагу окна: яркая блокировка будильника держит экран, пока приложение на экране. */
	@SuppressWarnings("deprecation")
	private void acquireScreenLock() {
		try {
			if (screenLock == null) {
				PowerManager power = (PowerManager) getContext().getSystemService(Context.POWER_SERVICE);
				screenLock = power.newWakeLock(PowerManager.SCREEN_BRIGHT_WAKE_LOCK, "krug:sync");
			}
			if (!screenLock.isHeld()) {
				screenLock.acquire(6 * 60 * 60 * 1000L);
			}
		} catch (Exception ignored) {
		}
	}

	private void releaseScreenLock() {
		try {
			if (screenLock != null && screenLock.isHeld()) {
				screenLock.release();
			}
		} catch (Exception ignored) {
		}
	}

	private void startService(Intent intent) {
		Context context = getContext();
		if (Build.VERSION.SDK_INT >= 26) {
			context.startForegroundService(intent);
		} else {
			context.startService(intent);
		}
	}

	private Intent command(String action) {
		return new Intent(getContext(), KrugAudioService.class).setAction(action);
	}

	/** Android 13 и новее: без разрешения шторка не покажет кнопки плеера. */
	private void requestNoticePermission() {
		if (getContext().checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
			return;
		}
		runOnUiThread(new Runnable() {
			@Override
			public void run() {
				getActivity().requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 7001);
			}
		});
	}

	/** Вызывается сервисом из любого потока. */
	void emit(String json) {
		emitSignal(stateSignal, json);
	}
}
