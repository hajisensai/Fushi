; *** Inno Setup version 6.5.0+ Hindi messages ***
;
; Maintained in the Fushi repository for Hindi (Devanagari) installer UI.

[LangOptions]
LanguageName=हिन्दी
LanguageID=$0439
LanguageCodePage=0
DialogFontName=Nirmala UI
DialogFontSize=9

[Messages]
SetupAppTitle=सेटअप
SetupWindowTitle=सेटअप - %1
UninstallAppTitle=अनइंस्टॉल
UninstallAppFullTitle=%1 अनइंस्टॉल

InformationTitle=जानकारी
ConfirmTitle=पुष्टि करें
ErrorTitle=त्रुटि

SetupLdrStartupMessage=यह %1 को इंस्टॉल करेगा। क्या आप जारी रखना चाहते हैं?
LdrCannotCreateTemp=अस्थायी फ़ाइल नहीं बन सकी। सेटअप रद्द किया गया
LdrCannotExecTemp=अस्थायी डायरेक्टरी में फ़ाइल चलाई नहीं जा सकी। सेटअप रद्द किया गया
HelpTextNote=

LastErrorMessage=%1।%n%nत्रुटि %2: %3
SetupFileMissing=इंस्टॉलेशन डायरेक्टरी में फ़ाइल %1 अनुपलब्ध है। कृपया समस्या ठीक करें या प्रोग्राम की नई प्रति प्राप्त करें।
SetupFileCorrupt=सेटअप फ़ाइलें दूषित हो गई हैं। कृपया प्रोग्राम की नई प्रति प्राप्त करें।
SetupFileCorruptOrWrongVer=सेटअप फ़ाइलें दूषित हो गई हैं, या सेटअप के इस संस्करण के अनुकूल नहीं हैं। कृपया समस्या ठीक करें या प्रोग्राम की नई प्रति प्राप्त करें।
InvalidParameter=कमांड लाइन में एक अमान्य पैरामीटर दिया गया था:%n%n%1
SetupAlreadyRunning=सेटअप पहले से चल रहा है।
WindowsVersionNotSupported=यह प्रोग्राम आपके कंप्यूटर पर चल रहे Windows के संस्करण का समर्थन नहीं करता है।
WindowsServicePackRequired=इस प्रोग्राम के लिए %1 Service Pack %2 या उसके बाद का संस्करण आवश्यक है।
NotOnThisPlatform=यह प्रोग्राम %1 पर नहीं चलेगा।
OnlyOnThisPlatform=यह प्रोग्राम %1 पर ही चलाया जाना चाहिए।
OnlyOnTheseArchitectures=यह प्रोग्राम केवल निम्नलिखित प्रोसेसर आर्किटेक्चर के लिए डिज़ाइन किए गए Windows के संस्करणों पर ही इंस्टॉल किया जा सकता है:%n%n%1
WinVersionTooLowError=इस प्रोग्राम के लिए %1 संस्करण %2 या उसके बाद का संस्करण आवश्यक है।
WinVersionTooHighError=यह प्रोग्राम %1 संस्करण %2 या उसके बाद के संस्करण पर इंस्टॉल नहीं किया जा सकता।
AdminPrivilegesRequired=इस प्रोग्राम को इंस्टॉल करते समय आपका व्यवस्थापक (Administrator) के रूप में लॉग इन होना आवश्यक है।
PowerUserPrivilegesRequired=इस प्रोग्राम को इंस्टॉल करते समय आपका व्यवस्थापक (Administrator) या Power Users समूह के सदस्य के रूप में लॉग इन होना आवश्यक है।
SetupAppRunningError=सेटअप ने पाया है कि %1 वर्तमान में चल रहा है।%n%nकृपया इसके सभी चलते हुए इंस्टेंस बंद करें, फिर जारी रखने के लिए 'ठीक है' पर क्लिक करें, या बाहर निकलने के लिए 'रद्द करें' पर क्लिक करें।
UninstallAppRunningError=अनइंस्टॉलर ने पाया है कि %1 वर्तमान में चल रहा है।%n%nकृपया इसके सभी चलते हुए इंस्टेंस बंद करें, फिर जारी रखने के लिए 'ठीक है' पर क्लिक करें, या बाहर निकलने के लिए 'रद्द करें' पर क्लिक करें।

;Inno6
PrivilegesRequiredOverrideTitle=इंस्टॉलेशन मोड चुनें
PrivilegesRequiredOverrideInstruction=इंस्टॉलेशन मोड चुनें
PrivilegesRequiredOverrideText1=%1 को सभी उपयोगकर्ताओं के लिए (प्रशासनिक विशेषाधिकार आवश्यक), या केवल आपके लिए इंस्टॉल किया जा सकता है।
PrivilegesRequiredOverrideText2=%1 को केवल आपके लिए, या सभी उपयोगकर्ताओं के लिए (प्रशासनिक विशेषाधिकार आवश्यक) इंस्टॉल किया जा सकता है।
PrivilegesRequiredOverrideAllUsers=सभी उपयोगकर्ताओं के लिए इंस्टॉल करें (&A)
PrivilegesRequiredOverrideAllUsersRecommended=सभी उपयोगकर्ताओं के लिए इंस्टॉल करें (अनुशंसित) (&A)
PrivilegesRequiredOverrideCurrentUser=केवल मेरे लिए इंस्टॉल करें (&M)
PrivilegesRequiredOverrideCurrentUserRecommended=केवल मेरे लिए इंस्टॉल करें (अनुशंसित) (&M)
;Inno6

ErrorCreatingDir=सेटअप डायरेक्टरी "%1" नहीं बना सका
ErrorTooManyFilesInDir=डायरेक्टरी "%1" में फ़ाइल नहीं बन सकी क्योंकि इसमें बहुत अधिक फ़ाइलें हैं

ExitSetupTitle=सेटअप से बाहर निकलें
ExitSetupMessage=सेटअप पूरा नहीं हुआ है। यदि आप अभी बाहर निकलते हैं, तो प्रोग्राम इंस्टॉल नहीं होगा।%n%nइंस्टॉलेशन पूरा करने के लिए आप किसी अन्य समय सेटअप को फिर से चला सकते हैं।%n%nक्या आप सेटअप से बाहर निकलना चाहते हैं?
AboutSetupMenuItem=सेटअप के बारे में (&A)...
AboutSetupTitle=सेटअप के बारे में
AboutSetupMessage=%1 संस्करण %2%n%3%n%n%1 होमपेज:%n%4
AboutSetupNote=
TranslatorNote=

ButtonBack=वापस (&B)
ButtonNext=अगला (&N)
ButtonInstall=इंस्टॉल करें (&I)
ButtonOK=ठीक है
ButtonCancel=रद्द करें
ButtonYes=हाँ (&Y)
ButtonYesToAll=सभी के लिए हाँ (&A)
ButtonNo=नहीं (&N)
ButtonNoToAll=सभी के लिए नहीं (&O)
ButtonFinish=समाप्त (&F)
ButtonBrowse=ब्राउज़ करें (&B)...
ButtonWizardBrowse=ब्राउज़ करें (&R)...
ButtonNewFolder=नया फ़ोल्डर बनाएं (&M)

SelectLanguageTitle=सेटअप भाषा चुनें
SelectLanguageLabel=इंस्टॉलेशन के दौरान उपयोग करने के लिए भाषा चुनें।

ClickNext=जारी रखने के लिए 'अगला' पर क्लिक करें, या सेटअप से बाहर निकलने के लिए 'रद्द करें' पर क्लिक करें।
BeveledLabel=
BrowseDialogTitle=फ़ोल्डर चुनें
BrowseDialogLabel=नीचे दी गई सूची से एक फ़ोल्डर चुनें, फिर 'ठीक है' पर क्लिक करें।
NewFolderName=नया फ़ोल्डर

WelcomeLabel1=[name] सेटअप विज़ार्ड में आपका स्वागत है
WelcomeLabel2=यह आपके कंप्यूटर पर [name/ver] को इंस्टॉल करेगा।%n%nजारी रखने से पहले अन्य सभी एप्लिकेशन बंद करने की अनुशंसा की जाती है।

WizardPassword=पासवर्ड
PasswordLabel1=यह इंस्टॉलेशन पासवर्ड से सुरक्षित है।
PasswordLabel3=कृपया पासवर्ड दर्ज करें, फिर जारी रखने के लिए 'अगला' पर क्लिक करें। पासवर्ड केस-संवेदी है।
PasswordEditLabel=पासवर्ड (&P):
IncorrectPassword=आपने जो पासवर्ड दर्ज किया है वह सही नहीं है। कृपया पुनः प्रयास करें।

WizardLicense=लाइसेंस अनुबंध
LicenseLabel=जारी रखने से पहले कृपया निम्नलिखित महत्वपूर्ण जानकारी पढ़ें।
LicenseLabel3=कृपया निम्नलिखित लाइसेंस अनुबंध पढ़ें। इंस्टॉलेशन जारी रखने से पहले आपको इस अनुबंध की शर्तों को स्वीकार करना होगा।
LicenseAccepted=मैं अनुबंध स्वीकार करता हूँ (&A)
LicenseNotAccepted=मैं अनुबंध स्वीकार नहीं करता हूँ (&D)

WizardInfoBefore=जानकारी
InfoBeforeLabel=जारी रखने से पहले कृपया निम्नलिखित महत्वपूर्ण जानकारी पढ़ें।
InfoBeforeClickLabel=जब आप सेटअप जारी रखने के लिए तैयार हों, तो 'अगला' पर क्लिक करें।
WizardInfoAfter=जानकारी
InfoAfterLabel=जारी रखने से पहले कृपया निम्नलिखित महत्वपूर्ण जानकारी पढ़ें।
InfoAfterClickLabel=जब आप सेटअप जारी रखने के लिए तैयार हों, तो 'अगला' पर क्लिक करें।

WizardUserInfo=उपयोगकर्ता जानकारी
UserInfoDesc=कृपया अपनी जानकारी दर्ज करें।
UserInfoName=उपयोगकर्ता नाम (&U):
UserInfoOrg=संगठन (&O):
UserInfoSerial=सीरियल नंबर (&S):
UserInfoNameRequired=आपको एक नाम दर्ज करना होगा।

WizardSelectDir=गंतव्य स्थान चुनें
SelectDirDesc=[name] को कहाँ इंस्टॉल किया जाना चाहिए?
SelectDirLabel3=सेटअप [name] को निम्नलिखित फ़ोल्डर में इंस्टॉल करेगा।
SelectDirBrowseLabel=जारी रखने के लिए 'अगला' पर क्लिक करें। यदि आप कोई भिन्न फ़ोल्डर चुनना चाहते हैं, तो 'ब्राउज़ करें' पर क्लिक करें।
;Inno6
DiskSpaceGBLabel=कम से कम [gb] GB खाली स्थान आवश्यक है।
;Inno6
DiskSpaceMBLabel=कम से कम [mb] MB खाली स्थान आवश्यक है।
CannotInstallToNetworkDrive=सेटअप नेटवर्क ड्राइव पर इंस्टॉल नहीं कर सकता।
CannotInstallToUNCPath=सेटअप UNC पथ पर इंस्टॉल नहीं कर सकता।
InvalidPath=आपको ड्राइव अक्षर सहित पूरा पथ दर्ज करना होगा; उदाहरण के लिए:%n%nC:\APP%n%nया इस रूप में UNC पथ:%n%n\\server\share
InvalidDrive=आपके द्वारा चुना गया ड्राइव या UNC शेयर मौजूद नहीं है या उस तक पहुँचा नहीं जा सकता। कृपया कोई अन्य चुनें।
DiskSpaceWarningTitle=पर्याप्त डिस्क स्थान नहीं है
DiskSpaceWarning=सेटअप को इंस्टॉल करने के लिए कम से कम %1 KB खाली स्थान की आवश्यकता है, लेकिन चुने गए ड्राइव में केवल %2 KB उपलब्ध है।%n%nक्या आप फिर भी जारी रखना चाहते हैं?
DirNameTooLong=फ़ोल्डर का नाम या पथ बहुत लंबा है।
InvalidDirName=फ़ोल्डर का नाम मान्य नहीं है।
BadDirName32=फ़ोल्डर के नाम में निम्नलिखित में से कोई भी अक्षर नहीं हो सकता:%n%n%1
DirExistsTitle=फ़ोल्डर मौजूद है
DirExists=फ़ोल्डर:%n%n%1%n%nपहले से मौजूद है। क्या आप फिर भी उस फ़ोल्डर में इंस्टॉल करना चाहते हैं?
DirDoesntExistTitle=फ़ोल्डर मौजूद नहीं है
DirDoesntExist=फ़ोल्डर:%n%n%1%n%nमौजूद नहीं है। क्या आप चाहते हैं कि फ़ोल्डर बनाया जाए?

WizardSelectComponents=घटक चुनें
SelectComponentsDesc=कौन-से घटक इंस्टॉल किए जाने चाहिए?
SelectComponentsLabel2=वे घटक चुनें जिन्हें आप इंस्टॉल करना चाहते हैं; जिन्हें आप इंस्टॉल नहीं करना चाहते उनका चयन हटाएं। जब आप जारी रखने के लिए तैयार हों तो 'अगला' पर क्लिक करें।
FullInstallation=पूर्ण इंस्टॉलेशन
CompactInstallation=संक्षिप्त इंस्टॉलेशन
CustomInstallation=कस्टम इंस्टॉलेशन
NoUninstallWarningTitle=घटक मौजूद हैं
NoUninstallWarning=सेटअप ने पाया है कि निम्नलिखित घटक आपके कंप्यूटर पर पहले से इंस्टॉल हैं:%n%n%1%n%nइन घटकों का चयन हटाने से वे अनइंस्टॉल नहीं होंगे।%n%nक्या आप फिर भी जारी रखना चाहते हैं?
ComponentSize1=%1 KB
ComponentSize2=%1 MB
;Inno6
ComponentsDiskSpaceGBLabel=वर्तमान चयन के लिए कम से कम [gb] GB खाली डिस्क स्थान आवश्यक है।
;Inno6
ComponentsDiskSpaceMBLabel=वर्तमान चयन के लिए कम से कम [mb] MB खाली डिस्क स्थान आवश्यक है।

WizardSelectTasks=अतिरिक्त कार्य चुनें
SelectTasksDesc=कौन-से अतिरिक्त कार्य किए जाने चाहिए?
SelectTasksLabel2=वे अतिरिक्त कार्य चुनें जिन्हें आप [name] को इंस्टॉल करते समय सेटअप से करवाना चाहते हैं, फिर 'अगला' पर क्लिक करें।

WizardSelectProgramGroup=Start मेनू फ़ोल्डर चुनें
SelectStartMenuFolderDesc=सेटअप को प्रोग्राम के शॉर्टकट कहाँ रखने चाहिए?
SelectStartMenuFolderLabel3=सेटअप निम्नलिखित Start मेनू फ़ोल्डर में प्रोग्राम के शॉर्टकट बनाएगा।
SelectStartMenuFolderBrowseLabel=जारी रखने के लिए 'अगला' पर क्लिक करें। यदि आप कोई भिन्न फ़ोल्डर चुनना चाहते हैं, तो 'ब्राउज़ करें' पर क्लिक करें।
MustEnterGroupName=आपको एक फ़ोल्डर नाम दर्ज करना होगा।
GroupNameTooLong=फ़ोल्डर का नाम या पथ बहुत लंबा है।
InvalidGroupName=फ़ोल्डर का नाम मान्य नहीं है।
BadGroupName=फ़ोल्डर के नाम में निम्नलिखित में से कोई भी अक्षर नहीं हो सकता:%n%n%1
NoProgramGroupCheck2=Start मेनू फ़ोल्डर न बनाएं (&D)

WizardReady=इंस्टॉल करने के लिए तैयार
ReadyLabel1=सेटअप अब आपके कंप्यूटर पर [name] को इंस्टॉल करने के लिए तैयार है।
ReadyLabel2a=इंस्टॉलेशन जारी रखने के लिए 'इंस्टॉल करें' पर क्लिक करें, या यदि आप किसी सेटिंग की समीक्षा करना या उसे बदलना चाहते हैं तो 'वापस' पर क्लिक करें।
ReadyLabel2b=इंस्टॉलेशन जारी रखने के लिए 'इंस्टॉल करें' पर क्लिक करें।
ReadyMemoUserInfo=उपयोगकर्ता जानकारी:
ReadyMemoDir=गंतव्य स्थान:
ReadyMemoType=सेटअप प्रकार:
ReadyMemoComponents=चयनित घटक:
ReadyMemoGroup=Start मेनू फ़ोल्डर:
ReadyMemoTasks=अतिरिक्त कार्य:

;Inno6
ButtonStopDownload=डाउनलोड रोकें (&S)
StopDownload=क्या आप वाकई डाउनलोड रोकना चाहते हैं?
ErrorDownloadAborted=डाउनलोड रद्द किया गया
ErrorDownloadFailed=डाउनलोड विफल रहा: %1 %2
ErrorDownloadSizeFailed=आकार प्राप्त करने में विफल: %1 %2
ErrorProgress=अमान्य प्रगति: %2 में से %1
ErrorFileSize=अमान्य फ़ाइल आकार: %1 अपेक्षित था, %2 प्राप्त हुआ

;Inno65
DownloadingLabel2=फ़ाइलें डाउनलोड हो रही हैं...
;Inno65

; *** TExtractionWizardPage wizard page and Extract7ZipArchive
ButtonStopExtraction=एक्सट्रैक्शन रोकें (&S)
StopExtraction=क्या आप वाकई एक्सट्रैक्शन रोकना चाहते हैं?
ErrorExtractionAborted=एक्सट्रैक्शन रद्द किया गया
ErrorExtractionFailed=एक्सट्रैक्शन विफल रहा: %1
;Inno6

;Inno65
ExtractingLabel=फ़ाइलें एक्सट्रैक्ट हो रही हैं...

; *** Archive extraction failure details
ArchiveIncorrectPassword=गलत पासवर्ड
ArchiveIsCorrupted=आर्काइव दूषित है
ArchiveUnsupportedFormat=आर्काइव प्रारूप समर्थित नहीं है
;Inno65
;Inno6

WizardPreparing=इंस्टॉलेशन की तैयारी हो रही है
PreparingDesc=सेटअप आपके कंप्यूटर पर [name] को इंस्टॉल करने की तैयारी कर रहा है।
PreviousInstallNotCompleted=पिछले प्रोग्राम का इंस्टॉलेशन/अनइंस्टॉलेशन पूरा नहीं हुआ था। उस इंस्टॉलेशन को पूरा करने के लिए आपको अपना कंप्यूटर रीस्टार्ट करना होगा।%n%nकंप्यूटर रीस्टार्ट करने के बाद, [name] का इंस्टॉलेशन पूरा करने के लिए सेटअप को फिर से चलाएं।
CannotContinue=सेटअप जारी नहीं रख सकता। बाहर निकलने के लिए 'रद्द करें' पर क्लिक करें।
ApplicationsFound=निम्नलिखित एप्लिकेशन उन फ़ाइलों का उपयोग कर रहे हैं जिन्हें सेटअप द्वारा अपडेट किया जाना आवश्यक है। यह अनुशंसित है कि आप सेटअप को इन एप्लिकेशन को स्वचालित रूप से बंद करने की अनुमति दें।
ApplicationsFound2=निम्नलिखित एप्लिकेशन उन फ़ाइलों का उपयोग कर रहे हैं जिन्हें सेटअप द्वारा अपडेट किया जाना आवश्यक है। यह अनुशंसित है कि आप सेटअप को इन एप्लिकेशन को स्वचालित रूप से बंद करने की अनुमति दें। इंस्टॉलेशन पूरा होने के बाद, सेटअप इन एप्लिकेशन को पुनः प्रारंभ करने का प्रयास करेगा।
CloseApplications=एप्लिकेशन स्वचालित रूप से बंद करें (&A)
DontCloseApplications=एप्लिकेशन बंद न करें (&D)
ErrorCloseApplications=सेटअप सभी एप्लिकेशन को स्वचालित रूप से बंद नहीं कर सका। यह अनुशंसित है कि आप जारी रखने से पहले सेटअप द्वारा अपडेट की जाने वाली फ़ाइलों का उपयोग करने वाले सभी एप्लिकेशन बंद कर दें।
;Inno6
PrepareToInstallNeedsRestart=सेटअप को आपका कंप्यूटर रीस्टार्ट करना होगा। कंप्यूटर रीस्टार्ट करने के बाद, [name] का इंस्टॉलेशन पूरा करने के लिए सेटअप को फिर से चलाएं।%n%nक्या आप अभी रीस्टार्ट करना चाहते हैं?
;Inno6

WizardInstalling=इंस्टॉल हो रहा है
InstallingLabel=कृपया प्रतीक्षा करें, सेटअप आपके कंप्यूटर पर [name] को इंस्टॉल कर रहा है।

FinishedHeadingLabel=[name] सेटअप विज़ार्ड पूरा हो रहा है
FinishedLabelNoIcons=सेटअप ने आपके कंप्यूटर पर [name] को इंस्टॉल करना पूरा कर लिया है।
FinishedLabel=सेटअप ने आपके कंप्यूटर पर [name] को इंस्टॉल करना पूरा कर लिया है। इंस्टॉल किए गए शॉर्टकट चुनकर एप्लिकेशन को लॉन्च किया जा सकता है।
ClickFinish=सेटअप से बाहर निकलने के लिए 'समाप्त' पर क्लिक करें।
FinishedRestartLabel=[name] का इंस्टॉलेशन पूरा करने के लिए, सेटअप को आपका कंप्यूटर रीस्टार्ट करना होगा। क्या आप अभी रीस्टार्ट करना चाहते हैं?
FinishedRestartMessage=[name] का इंस्टॉलेशन पूरा करने के लिए, सेटअप को आपका कंप्यूटर रीस्टार्ट करना होगा।%n%nक्या आप अभी रीस्टार्ट करना चाहते हैं?
ShowReadmeCheck=हाँ, मैं README फ़ाइल देखना चाहता हूँ
YesRadio=हाँ, अभी कंप्यूटर रीस्टार्ट करें (&Y)
NoRadio=नहीं, मैं कंप्यूटर बाद में रीस्टार्ट करूँगा (&N)
RunEntryExec=%1 चलाएं
RunEntryShellExec=%1 देखें

ChangeDiskTitle=सेटअप को अगली डिस्क की आवश्यकता है
SelectDiskLabel2=कृपया डिस्क %1 डालें और 'ठीक है' पर क्लिक करें।%n%nयदि इस डिस्क की फ़ाइलें नीचे प्रदर्शित फ़ोल्डर के अलावा किसी अन्य फ़ोल्डर में मिल सकती हैं, तो सही पथ दर्ज करें या 'ब्राउज़ करें' पर क्लिक करें।
PathLabel=पथ (&P):
FileNotInDir2=फ़ाइल "%1" "%2" में नहीं मिली। कृपया सही डिस्क डालें या कोई अन्य फ़ोल्डर चुनें।
SelectDirectoryLabel=कृपया अगली डिस्क का स्थान निर्दिष्ट करें।

SetupAborted=सेटअप पूरा नहीं हुआ।%n%nकृपया समस्या ठीक करें और सेटअप को फिर से चलाएं।
;Inno6
AbortRetryIgnoreSelectAction=कार्रवाई चुनें
AbortRetryIgnoreRetry=पुनः प्रयास करें (&R)
AbortRetryIgnoreIgnore=त्रुटि अनदेखी करें और जारी रखें (&I)
AbortRetryIgnoreCancel=इंस्टॉलेशन रद्द करें
;Inno6

;Inno65
RetryCancelSelectAction=कार्रवाई चुनें
RetryCancelRetry=पुनः प्रयास करें (&R)
RetryCancelCancel=रद्द करें
;Inno65
;Inno6

StatusClosingApplications=एप्लिकेशन बंद किए जा रहे हैं...
StatusCreateDirs=डायरेक्टरी बनाई जा रही हैं...
StatusExtractFiles=फ़ाइलें एक्सट्रैक्ट की जा रही हैं...
StatusDownloadFiles=फ़ाइलें डाउनलोड की जा रही हैं...
StatusCreateIcons=शॉर्टकट बनाए जा रहे हैं...
StatusCreateIniEntries=INI प्रविष्टियाँ बनाई जा रही हैं...
StatusCreateRegistryEntries=Registry प्रविष्टियाँ बनाई जा रही हैं...
StatusRegisterFiles=फ़ाइलें पंजीकृत की जा रही हैं...
StatusSavingUninstall=अनइंस्टॉल जानकारी सहेजी जा रही है...
StatusRunProgram=इंस्टॉलेशन पूरा किया जा रहा है...
StatusRestartingApplications=एप्लिकेशन पुनः प्रारंभ किए जा रहे हैं...
StatusRollback=परिवर्तन वापस लिए जा रहे हैं...

ErrorInternal2=आंतरिक त्रुटि: %1
ErrorFunctionFailedNoCode=%1 विफल रहा
ErrorFunctionFailed=%1 विफल रहा; कोड %2
ErrorFunctionFailedWithMessage=%1 विफल रहा; कोड %2।%n%3
ErrorExecutingProgram=फ़ाइल चलाई नहीं जा सकी:%n%1

ErrorRegOpenKey=Registry कुंजी खोलने में त्रुटि:%n%1\%2
ErrorRegCreateKey=Registry कुंजी बनाने में त्रुटि:%n%1\%2
ErrorRegWriteKey=Registry कुंजी लिखने में त्रुटि:%n%1\%2

ErrorIniEntry=फ़ाइल "%1" में INI प्रविष्टि बनाने में त्रुटि।

;Inno6
FileAbortRetryIgnoreSkipNotRecommended=यह फ़ाइल छोड़ें (अनुशंसित नहीं) (&S)
FileAbortRetryIgnoreIgnoreNotRecommended=त्रुटि अनदेखी करें और जारी रखें (अनुशंसित नहीं) (&I)
;Inno6

SourceIsCorrupted=स्रोत फ़ाइल दूषित है
SourceDoesntExist=स्रोत फ़ाइल "%1" मौजूद नहीं है
SourceVerificationFailed=स्रोत फ़ाइल सत्यापन विफल रहा: %1
VerificationSignatureDoesntExist=हस्ताक्षर फ़ाइल "%1" मौजूद नहीं है
VerificationSignatureInvalid=हस्ताक्षर फ़ाइल "%1" अमान्य है
VerificationKeyNotFound=हस्ताक्षर फ़ाइल "%1" एक अज्ञात कुंजी का उपयोग करती है
VerificationFileNameIncorrect=फ़ाइल नाम गलत है
VerificationFileTagIncorrect=फ़ाइल टैग गलत है
VerificationFileSizeIncorrect=फ़ाइल आकार गलत है
VerificationFileHashIncorrect=फ़ाइल हैश गलत है

;Inno6
ExistingFileReadOnly2=मौजूदा फ़ाइल को बदला नहीं जा सका क्योंकि यह केवल-पढ़ने के लिए (Read-only) चिह्नित है।
ExistingFileReadOnlyRetry=केवल-पढ़ने का गुण हटाएं और पुनः प्रयास करें (&R)
ExistingFileReadOnlyKeepExisting=मौजूदा फ़ाइल रखें (&K)
FileExistsSelectAction=कार्रवाई चुनें
FileExists2=फ़ाइल पहले से मौजूद है।
FileExistsOverwriteExisting=मौजूदा फ़ाइल को बदलें (&O)
FileExistsKeepExisting=मौजूदा फ़ाइल रखें (&K)
FileExistsOverwriteOrKeepAll=अगले टकरावों के लिए भी यही करें (&D)
ExistingFileNewerSelectAction=कार्रवाई चुनें
ExistingFileNewer2=मौजूदा फ़ाइल उस फ़ाइल से नई है जिसे सेटअप इंस्टॉल करने का प्रयास कर रहा है।
ExistingFileNewerOverwriteExisting=मौजूदा फ़ाइल को बदलें (&O)
ExistingFileNewerKeepExisting=मौजूदा फ़ाइल रखें (अनुशंसित) (&K)
ExistingFileNewerOverwriteOrKeepAll=अगले टकरावों के लिए भी यही करें (&D)
;Inno6
ErrorReadingExistingDest=मौजूदा फ़ाइल पढ़ने के प्रयास में त्रुटि हुई:
ErrorChangingAttr=मौजूदा फ़ाइल के गुण बदलने के प्रयास में त्रुटि हुई:
ErrorCreatingTemp=गंतव्य डायरेक्टरी में फ़ाइल बनाने के प्रयास में त्रुटि हुई:
ErrorDownloading=फ़ाइल डाउनलोड करने के प्रयास में त्रुटि हुई:
ErrorExtracting=आर्काइव एक्सट्रैक्ट करने के प्रयास में त्रुटि हुई:
ErrorReadingSource=स्रोत फ़ाइल पढ़ने के प्रयास में त्रुटि हुई:
ErrorCopying=फ़ाइल कॉपी करने के प्रयास में त्रुटि हुई:
ErrorReplacingExistingFile=मौजूदा फ़ाइल को बदलने के प्रयास में त्रुटि हुई:
ErrorRestartReplace=RestartReplace विफल रहा:
ErrorRenamingTemp=गंतव्य डायरेक्टरी में फ़ाइल का नाम बदलने के प्रयास में त्रुटि हुई:
ErrorRegisterServer=DLL/OCX पंजीकृत करने में असमर्थ: %1
ErrorRegSvr32Failed=RegSvr32 निकास कोड %1 के साथ विफल रहा
ErrorRegisterTypeLib=टाइप लाइब्रेरी पंजीकृत करने में असमर्थ: %1

;Inno6
UninstallDisplayNameMark=%1 (%2)
UninstallDisplayNameMarks=%1 (%2, %3)
UninstallDisplayNameMark32Bit=32-बिट
UninstallDisplayNameMark64Bit=64-बिट
UninstallDisplayNameMarkAllUsers=सभी उपयोगकर्ता
UninstallDisplayNameMarkCurrentUser=वर्तमान उपयोगकर्ता
;Inno6

ErrorOpeningReadme=README फ़ाइल खोलने के प्रयास में त्रुटि हुई।
ErrorRestartingComputer=सेटअप कंप्यूटर को रीस्टार्ट करने में विफल रहा। कृपया इसे मैन्युअल रूप से करें।

UninstallNotFound=फ़ाइल "%1" मौजूद नहीं है। अनइंस्टॉल नहीं किया जा सकता
UninstallOpenError=फ़ाइल "%1" खोली नहीं जा सकी। अनइंस्टॉल नहीं किया जा सकता
UninstallUnsupportedVer=अनइंस्टॉल लॉग फ़ाइल "%1" ऐसे प्रारूप में है जिसे अनइंस्टॉलर का यह संस्करण पहचानता नहीं है। अनइंस्टॉल नहीं किया जा सकता
UninstallUnknownEntry=अनइंस्टॉल लॉग में एक अज्ञात प्रविष्टि (%1) मिली
ConfirmUninstall=क्या आप वाकई %1 और इसके सभी घटकों को पूरी तरह से हटाना चाहते हैं?
UninstallOnlyOnWin64=यह इंस्टॉलेशन केवल 64-बिट Windows पर ही अनइंस्टॉल किया जा सकता है।
OnlyAdminCanUninstall=यह इंस्टॉलेशन केवल प्रशासनिक विशेषाधिकार वाले उपयोगकर्ता द्वारा ही अनइंस्टॉल किया जा सकता है।
UninstallStatusLabel=कृपया प्रतीक्षा करें, %1 को आपके कंप्यूटर से हटाया जा रहा है।
UninstalledAll=%1 को आपके कंप्यूटर से सफलतापूर्वक हटा दिया गया।
UninstalledMost=%1 का अनइंस्टॉलेशन पूरा हो गया।%n%nकुछ तत्व हटाए नहीं जा सके। इन्हें मैन्युअल रूप से हटाया जा सकता है।
UninstalledAndNeedsRestart=%1 का अनइंस्टॉलेशन पूरा करने के लिए, आपके कंप्यूटर को रीस्टार्ट करना आवश्यक है।%n%nक्या आप अभी रीस्टार्ट करना चाहते हैं?
UninstallDataCorrupted=फ़ाइल "%1" दूषित है। अनइंस्टॉल नहीं किया जा सकता

ConfirmDeleteSharedFileTitle=साझा फ़ाइल हटाएं?
ConfirmDeleteSharedFile2=सिस्टम इंगित करता है कि निम्नलिखित साझा फ़ाइल अब किसी भी प्रोग्राम द्वारा उपयोग नहीं की जा रही है। क्या आप चाहते हैं कि अनइंस्टॉलर इस साझा फ़ाइल को हटा दे?%n%nयदि कोई प्रोग्राम अभी भी इस फ़ाइल का उपयोग कर रहा है और इसे हटा दिया जाता है, तो वह प्रोग्राम ठीक से काम नहीं कर पाएगा। यदि आप अनिश्चित हैं, तो 'नहीं' चुनें। इस फ़ाइल को अपने सिस्टम पर रखने से कोई नुकसान नहीं होगा।
SharedFileNameLabel=फ़ाइल नाम:
SharedFileLocationLabel=स्थान:
WizardUninstalling=अनइंस्टॉलेशन स्थिति
StatusUninstalling=%1 अनइंस्टॉल हो रहा है...

ShutdownBlockReasonInstallingApp=%1 इंस्टॉल हो रहा है।
ShutdownBlockReasonUninstallingApp=%1 अनइंस्टॉल हो रहा है।

[CustomMessages]
NameAndVersion=%1 संस्करण %2
AdditionalIcons=अतिरिक्त शॉर्टकट:
CreateDesktopIcon=डेस्कटॉप शॉर्टकट बनाएं (&D)
CreateQuickLaunchIcon=क्विक लॉन्च शॉर्टकट बनाएं (&Q)
ProgramOnTheWeb=वेब पर %1
UninstallProgram=%1 अनइंस्टॉल करें
LaunchProgram=%1 लॉन्च करें
AssocFileExtension=%1 को %2 फ़ाइल एक्सटेंशन के साथ संबद्ध करें (&A)
AssocingFileExtension=%1 को %2 फ़ाइल एक्सटेंशन के साथ संबद्ध किया जा रहा है...
AutoStartProgramGroupDescription=स्टार्टअप:
AutoStartProgram=स्वचालित रूप से %1 चलाएं
AddonHostProgramNotFound=आपके द्वारा चुने गए फ़ोल्डर में %1 नहीं मिला।%n%nक्या आप फिर भी जारी रखना चाहते हैं?
