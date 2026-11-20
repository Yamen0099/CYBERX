const translations = {
  en: {
    navPaths:'Learning paths',navHow:'How it works',navCert:'Certificates',signIn:'Sign in',getStarted:'Get started',
    eyebrow:'THE NEXT GENERATION OF CYBERSECURITY EDUCATION',heroTitle:'Build real skills.<br><span>Defend the digital world.</span>',
    heroDescription:'Learn cybersecurity through structured courses, hands-on labs, and practical challenges designed for the next generation of defenders.',
    explorePaths:'Explore learning paths',seeHow:'See how it works',builtFor:'Built for curious minds',learnAtYourPace:'Learn at your own pace, from anywhere.',labStatus:'LAB STATUS',secureEnvironment:'Secure environment',yourJourney:'YOUR JOURNEY',keepBuilding:'Keep building your skills',
    structuredLearning:'Structured learning',handsOnLabs:'Hands-on labs',verifiedAchievements:'Verifiable achievements',learnAnywhere:'Learn anywhere',learningByDesign:'LEARNING, BY DESIGN',pathsTitle:'Choose your path<span class="accent-dot">.</span>',pathsDescription:'Build a strong foundation, then specialize in the field that drives your curiosity.',viewAllPaths:'View all paths',
    networkTitle:'Networking fundamentals',networkDesc:'Understand how devices connect, communicate, and move data across the internet.',linuxTitle:'Linux & system security',linuxDesc:'Get comfortable with the command line, operating systems, and core security concepts.',socTitle:'Security operations (SOC)',socDesc:'Learn to investigate alerts, analyze events, and respond to security incidents.',
    beyondTheory:'BEYOND THEORY',practiceTitle:'Knowledge matters.<br><span>Practice makes it real.</span>',practiceDesc:'Turn concepts into confidence with guided exercises and purpose-built training environments.',discoverLabs:'Discover CYBERX Labs',showYourProgress:'SHOW WHAT YOU KNOW',certificateTitle:'Earn it.<br><span>Prove it.</span>',certificateDesc:'Complete a learning path and earn a shareable achievement with a unique verification page.',uniqueId:'Unique credential ID',publicVerification:'Public verification link',shareable:'Ready to share',startToday:'YOUR NEXT CHAPTER STARTS HERE',ctaTitle:'Make your curiosity<br>your <span>strongest skill.</span>',ctaDesc:'A clearer path into cybersecurity starts with one step.',joinWaitlist:'Join the early access list',earlyAccess:'Early access preview · Courses and subscriptions are not live yet.',footerLine:'Learn. Practice. Defend. Built for the curious.'
  },
  ar: {
    navPaths:'المسارات التعليمية',navHow:'كيف تعمل المنصة',navCert:'الشهادات',signIn:'تسجيل الدخول',getStarted:'ابدأ الآن',
    eyebrow:'الجيل الجديد من تعليم الأمن السيبراني',heroTitle:'ابنِ مهارات حقيقية.<br><span>واحْمِ العالم الرقمي.</span>',
    heroDescription:'تعلّم الأمن السيبراني عبر دورات منظمة ومختبرات عملية وتحديات تدريبية صُممت للجيل القادم من خبراء الحماية.',
    explorePaths:'استكشف المسارات',seeHow:'اكتشف كيف تعمل',builtFor:'صُممت للعقول الفضولية',learnAtYourPace:'تعلّم بالسرعة التي تناسبك ومن أي مكان.',labStatus:'حالة المختبر',secureEnvironment:'بيئة تدريب آمنة',yourJourney:'رحلتك التعليمية',keepBuilding:'واصل تطوير مهاراتك',
    structuredLearning:'تعلم منظم',handsOnLabs:'مختبرات عملية',verifiedAchievements:'إنجازات قابلة للتحقق',learnAnywhere:'تعلّم من أي مكان',learningByDesign:'تعلم بتصميم مدروس',pathsTitle:'اختر مسارك<span class="accent-dot">.</span>',pathsDescription:'ابنِ أساساً قوياً، ثم تخصص في المجال الذي يثير فضولك.',viewAllPaths:'عرض كل المسارات',
    networkTitle:'أساسيات الشبكات',networkDesc:'افهم كيف تتصل الأجهزة وتتواصل وتتبادل البيانات عبر الإنترنت.',linuxTitle:'لينكس وأمن الأنظمة',linuxDesc:'أتقن سطر الأوامر وأنظمة التشغيل ومفاهيم الحماية الأساسية.',socTitle:'عمليات الأمن السيبراني SOC',socDesc:'تعلّم التحقيق في التنبيهات وتحليل الأحداث والاستجابة للحوادث الأمنية.',
    beyondTheory:'ما بعد النظريات',practiceTitle:'المعرفة مهمة.<br><span>والتطبيق يصنع الفرق.</span>',practiceDesc:'حوّل المفاهيم إلى خبرة من خلال تمارين موجهة وبيئات تدريب مصممة بعناية.',discoverLabs:'اكتشف مختبرات CYBERX',showYourProgress:'أثبت ما تعلمته',certificateTitle:'استحقها.<br><span>وأثبت مهاراتك.</span>',certificateDesc:'أكمل مسارك التعليمي واحصل على إنجاز قابل للمشاركة مع صفحة تحقق فريدة.',uniqueId:'رقم اعتماد فريد',publicVerification:'رابط تحقق عام',shareable:'جاهزة للمشاركة',startToday:'رحلتك القادمة تبدأ هنا',ctaTitle:'حوّل فضولك إلى<br><span>أقوى مهاراتك.</span>',ctaDesc:'خطوتك الأولى نحو عالم الأمن السيبراني تبدأ الآن.',joinWaitlist:'انضم إلى قائمة الوصول المبكر',earlyAccess:'معاينة مبكرة · الدورات والاشتراكات غير متاحة للبيع بعد.',footerLine:'تعلّم. طبّق. احمِ. صُممت للعقول الفضولية.'
  }
};
let currentLang = 'en';
const toggle = document.getElementById('languageToggle');
toggle.addEventListener('click', () => {
  currentLang = currentLang === 'en' ? 'ar' : 'en';
  document.documentElement.lang = currentLang;
  document.documentElement.dir = currentLang === 'ar' ? 'rtl' : 'ltr';
  toggle.textContent = currentLang === 'en' ? 'العربية' : 'English';
  document.querySelectorAll('[data-i18n]').forEach(el => {
    const key = el.dataset.i18n;
    if (translations[currentLang][key]) el.innerHTML = translations[currentLang][key];
  });
});
const mobileMenu = document.getElementById('mobileMenu');
mobileMenu.addEventListener('click', () => {
  const nav = document.querySelector('.main-nav');
  const visible = nav.style.display === 'flex';
  nav.style.display = visible ? '' : 'flex';
  nav.style.position = visible ? '' : 'absolute';
  nav.style.top = visible ? '' : '69px';
  nav.style.left = visible ? '' : '0';
  nav.style.right = visible ? '' : '0';
  nav.style.padding = visible ? '' : '18px';
  nav.style.background = visible ? '' : '#0d1625';
  nav.style.border = visible ? '' : '1px solid rgba(150,180,220,.13)';
  nav.style.flexDirection = visible ? '' : 'column';
  nav.style.margin = '0';
});
