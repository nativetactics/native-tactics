-- Native Tactics: «Сообщить о проблеме». Built into an app by make_report_app.sh.
-- Order: picture of the game frame first (the moment of the problem), then two short questions, then the zip.
on run
	set mePath to POSIX path of (path to me)
	set collector to mePath & "Contents/Resources/collect_report.sh"
	set here to do shell script "dirname " & quoted form of mePath
	set gameApp to ""
	try
		set gameApp to do shell script "/bin/zsh " & quoted form of collector & " find-app " & quoted form of here
	end try
	if gameApp is "" then
		set gameApp to POSIX path of (choose file with prompt "Выберите приложение игры Native Tactics (choose the game app)" of type {"com.apple.application-bundle"})
	end if
	set snapDir to do shell script "/bin/zsh " & quoted form of collector & " snap " & quoted form of gameApp
	try
		set cats to {"Игра вылетела или закрылась (Crash)", "Игра зависла (Freeze)", "Мышь работает не так (Mouse)", "Клавиатура работает не так (Keyboard)", "Геймпад работает не так (Gamepad)", "Картинка или звук (Graphics / sound)", "Другое (Other)"}
		set pick to choose from list cats with title "Сообщить о проблеме" with prompt "Что случилось? (What happened?)" default items {item 3 of cats}
		if pick is false then error number -128
		set d to display dialog "Коротко: что вы делали и что пошло не так?" & return & "(Briefly: what were you doing, what went wrong?)" default answer "" with title "Сообщить о проблеме" buttons {"Отмена", "Собрать отчёт"} default button 2 cancel button 1
		set noteText to text returned of d
	on error number -128
		do shell script "case " & quoted form of snapDir & " in *stm-report.*) rm -rf " & quoted form of snapDir & ";; esac"
		return
	end try
	set outZip to do shell script "/bin/zsh " & quoted form of collector & " collect " & quoted form of gameApp & " " & quoted form of (item 1 of pick) & " " & quoted form of noteText & " " & quoted form of snapDir
	set r to display dialog "Отчёт сохранён на Рабочем столе (saved on the Desktop):" & return & return & outZip & return & return & "Отправьте этот файл разработчику. Сохранения и ключи в него не входят." & return & "(Send this file to the developer. No saves or keys inside.)" with title "Сообщить о проблеме" buttons {"Показать в Finder", "Готово"} default button 1
	if button returned of r is "Показать в Finder" then do shell script "open -R " & quoted form of outZip
end run
