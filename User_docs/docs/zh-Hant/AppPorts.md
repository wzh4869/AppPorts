# 簡介

AppPorts 是一款免費、開源的 macOS 應用與資料遷移工具。它幫助你把佔空間的應用、應用資料和自己的資料夾放到外部儲存，並管理本地入口、接回和還原。你可以保留需要的內容，同時為 Mac 的內建儲存騰出空間。

應用和資料可以分別遷移。例如，你可以只搬走一個大型應用，也可以把應用留在本機，只遷移它支援遷移的資料目錄。不同內容有不同的限制，AppPorts 會根據所選項目提供相應操作。

使用 AppPorts 前，請先瞭解[邊界與共識](/docs/consensus)，看看它能做什麼、不能做什麼，以及為什麼需要提前做好備份。

## 這份文件怎麼用 {#reading}

這份文件面向日常使用 AppPorts 的使用者，幫助你完成準備、遷移、還原，以及遇到問題後的處理。

- **第一次使用**：從[快速開始](/docs/faststart)完成安裝和一次遷移。
- **日常查看外接磁碟**：開啟預設的[總覽](/docs/storage-guide#overview)，檢視狀態、容量、測速、待處理事項與多塊外接磁碟切換。
- **已經知道要搬什麼**：直接看[遷移應用](/docs/core)或[遷移資料](/docs/datamigrae/operation)。
- **想把內容搬回來或恢復入口**：看[還原、接回與解除連結](/docs/restore)，其中也說明遺留資料卷的永久刪除與孤兒卷認領。
- **想知道為什麼這樣設計**：閱讀「原理」；想了解實驗過程與方案取捨，再看[部落格](/docs/blog/overview)。
- **遇到陌生名詞或異常提示**：查[名詞解釋](/docs/glossary)、[徽章與狀態](/docs/badges)或[常見問題與排查](/docs/faq)。

目前文件按最新介面和行為整理，包含尚未隨正式版發出的開發改動。已發佈版本的變化見[更新日誌](/docs/changelog)；使用較早版本時，請留意文中的版本說明。

還可以參考 [DeepWiki 上的 AppPorts 文件](https://deepwiki.com/wzh4869/AppPorts)進一步瞭解專案。AppPorts 的來源，見[作者的部落格文章](https://www.shimoko.com/p/appports/)。

想了解遷移方案是怎樣形成的，可以閱讀[部落格](/docs/blog/overview)：從實驗過程與失敗結果中，瞭解 AppPorts 的取捨。

## AppPorts 的產品哲學 {#philosophy}

| 原則 | 對使用意味著什麼 |
| --- | --- |
| 透明體驗 | 儘量保留熟悉的開啟方式，讓應用搬到外接磁碟後仍能從本地入口啟動。 |
| 策略穩定 | 優先採用經過驗證的方式；遇到無法確認的資料、權限或目標衝突時，先說明問題。 |
| 低系統負擔 | 減少不必要的背景工作；磁碟維護與應用程式更新守護按事件和實際狀態執行，也可在設定中關閉。 |
| 廣泛國際化 | 讓更多語言的使用者能夠使用 AppPorts，並持續改善翻譯。 |
| 無障礙友好 | 為介面操作、狀態提示和輔助技術提供支援。 |

這些原則也意味著保留選擇：只遷移應用的使用者不必先研究容器資料；不滿足掛載條件時，可以讓資料繼續留在本機。遷移後的內容仍依賴外接磁碟，重要資料也仍需要備份。

## 開始之前 {#before-start}

先了解要搬的是應用本體還是應用資料，再確認外接磁碟和權限。AppPorts 不會把不支援的目錄變成可遷移目錄，也不能保證任意應用在任意儲存裝置上都能照常工作。

[![側邊欄按內容分為「應用程式」「工具目錄」「應用程式資料」和「目錄遷移」。圖中已選取目錄遷移，可在右側加入本機資料夾（簡體中文介面）。](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-navigation-e9d2f12c105517f2.png?sign=YXYXzqUxWXjfroVApwggGfQ0rJu9H2ScYHnjNVr6iMc%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-navigation-e9d2f12c105517f2.png?sign=YXYXzqUxWXjfroVApwggGfQ0rJu9H2ScYHnjNVr6iMc%3D%3A0)

*舊版側邊欄截圖（目前版本預設啟動頁面為「總覽」，側邊欄包含「總覽」「應用遷移」「應用資料」「工具目錄」和「目錄遷移」，簡體中文介面）。圖中已選取目錄遷移，可在右側加入本機資料夾。*

繼續閱讀：[邊界與共識](/docs/consensus) · [快速開始](/docs/faststart) · [外接磁碟與日常使用](/docs/storage-guide) · [隱私政策](/docs/privacy) · [開源許可](/docs/licenses)
