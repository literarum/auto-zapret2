# Zapret2 Adaptive Suite

Обход блокировок для Windows в одно нажатие: установка, подбор стратегии и автозапуск.
Инструкция для пользователя: [package/README_RU.txt](package/README_RU.txt).

| Папка | Что внутри |
|---|---|
| `package/` | Готовый комплект: то, что попадает в архив |
| `package/Adaptive/Engine.ps1` | Единый движок: служба, задания, сеть, оценка, сборка стратегий |
| `package/Zapret2/` | Сторонняя сборка zapret2-next 0.4.6 с ядром zapret2 1.0.5.2 |
| `src/` | Исходник окна `Launcher.exe` |
| `build/` | Сборка окна, манифеста и архива |
| `tests/` | Тесты логики и сквозной тест в Windows |
| `docs/AUDIT.md` | Что нашёл аудит версии 2.4 и как исправлено |

После любого изменения в `package/` или `src/` пересоберите манифест, иначе установщик откажется ставить комплект:

```
pwsh build/Build.ps1 -Zip Zapret2_Adaptive_Suite.zip
pwsh tests/Engine.Tests.ps1
```

`tests/Windows.Install.ps1` ставит настоящую службу и драйвер. Он запускается только в CI.
