-- Native Tactics: «Сообщить о проблеме». Built into an app by make_report_app.sh.
-- Works for nxnative games, stm-native games, and Native Tactics.app itself (including drag-and-drop).
on run
	my runReport("")
end run

on open theItems
	if (count of theItems) > 0 then
		my runReport(POSIX path of (item 1 of theItems))
	else
		my runReport("")
	end if
end open

on runReport(forcedApp)
	set mePath to POSIX path of (path to me)
	set collector to mePath & "Contents/Resources/collect_report.sh"
	set here to do shell script "dirname " & quoted form of mePath
	set gameApp to forcedApp
	if gameApp is "" then
		try
			set gameApp to do shell script "/bin/zsh " & quoted form of collector & " find-app " & quoted form of here
		end try
	end if
	if gameApp is "" then
		set gameApp to POSIX path of (choose file with prompt "Выберите приложение игры или Native Tactics.app (choose the game app)" of type {"com.apple.application-bundle"})
	end if
	set snapDir to do shell script "/bin/zsh " & quoted form of collector & " snap " & quoted form of gameApp
	try
		set appBase to do shell script "basename " & quoted form of gameApp
		set cats to {"Игра вылетела или закрылась (Crash)", "Игра зависла (Freeze)", "Мышь работает не так (Mouse)", "Клавиатура работает не так (Keyboard)", "Геймпад работает не так (Gamepad)", "Картинка или звук (Graphics / sound)", "Проблема в Native Tactics (Launcher / build)", "Другое (Other)"}
		set pick to choose from list cats with title "Сообщить о проблеме — " & appBase with prompt "Что случилось? (What happened?)" default items {item 1 of cats}
		if pick is false then error number -128
		set d to display dialog "Коротко: что вы делали и что пошло не так?" & return & "(Briefly: what were you doing, what went wrong?)" default answer "" with title "Сообщить о проблеме — " & appBase buttons {"Отмена", "Собрать отчёт"} default button 2 cancel button 1
		set noteText to text returned of d
	on error number -128
		do shell script "case " & quoted form of snapDir & " in *stm-report.*) rm -rf " & quoted form of snapDir & ";; esac"
		return
	end try
	set outZip to do shell script "/bin/zsh " & quoted form of collector & " collect " & quoted form of gameApp & " " & quoted form of (item 1 of pick) & " " & quoted form of noteText & " " & quoted form of snapDir
	set r to display dialog "Отчёт сохранён на Рабочем столе (saved on the Desktop):" & return & return & outZip & return & return & "Отправьте этот файл разработчику. Личные пути, сохранения и ключи в него не входят." & return & "(Send this file to the developer. Personal paths, saves and keys are excluded.)" with title "Сообщить о проблеме" buttons {"Показать в Finder", "Готово"} default button 1
	if button returned of r is "Показать в Finder" then do shell script "open -R " & quoted form of outZip
end runReport
