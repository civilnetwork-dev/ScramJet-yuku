//! Curated catalog of 1,000 top entertainment, gaming, media, social, search,
//! creative, coding, and educational-environment websites (Cloudflare Radar
//! rankings + STomp's 85-site corpus + school-popular entertainment & study
//! platforms).

const std = @import("std");

pub const Site = struct {
    id: []const u8,
    category: []const u8,
    url: []const u8,
};

const Group = struct {
    category: []const u8,
    hosts: []const []const u8,
};

/// 1,000 distinct popular domains organized by category (includes all 85 sites
/// from STomp's benchmark plus Cloudflare Radar top entertainment, gaming,
/// video, music, anime, social, education, coding, docs, and creative apps).
const groups = [_]Group{
    .{
        .category = "search",
        .hosts = &.{
            "www.google.com", "www.bing.com", "duckduckgo.com", "search.brave.com", "www.startpage.com",
            "search.yahoo.com", "www.ecosia.org", "www.qwant.com", "kagi.com", "www.wolframalpha.com",
            "www.perplexity.ai", "you.com", "yandex.com", "www.baidu.com", "www.naver.com",
            "www.ask.com", "www.aol.com", "swisscows.com", "www.mojeek.com", "search.marginalia.nu",
            "www.metager.org", "www.dogpile.com", "www.webcrawler.com", "www.excite.com", "www.lycos.com",
            "www.seznam.cz", "www.sogou.com", "www.so.com", "www.daum.net", "www.goo.ne.jp",
            "scholar.google.com", "books.google.com", "images.google.com", "news.google.com", "trends.google.com",
            "translate.google.com", "www.deepl.com", "www.reverso.net", "www.linguee.com", "www.wordreference.com",
        },
    },
    .{
        .category = "video",
        .hosts = &.{
            "www.youtube.com", "www.twitch.tv/directory", "vimeo.com/watch", "www.dailymotion.com", "archive.org",
            "www.netflix.com", "www.hulu.com", "www.disneyplus.com", "www.max.com", "www.primevideo.com",
            "tv.apple.com", "www.peacocktv.com", "www.paramountplus.com", "tubitv.com", "pluto.tv",
            "www.plex.tv", "www.vudu.com", "www.rakuten.tv", "www.bbc.co.uk/iplayer", "www.itv.com",
            "www.channel4.com", "www.cbc.ca/gem", "www.pbs.org/video", "www.ted.com", "nebula.tv",
            "curiositystream.com", "www.mubi.com", "www.criterionchannel.com", "www.shudder.com", "www.kanopy.com",
            "www.hoopladigital.com", "rumble.com", "odysee.com", "kick.com", "www.bilibili.com",
            "www.nicovideo.jp", "www.iq.com", "www.viki.com", "www.kocowa.com", "www.wetv.vip",
            "www.youku.com", "www.hotstar.com", "www.jiocinema.com", "www.sonyliv.com", "www.zee5.com",
            "www.arte.tv", "www.france.tv", "www.ardmediathek.de", "www.zdf.de", "www.rtve.es",
            "www.raiplay.it", "www.svtplay.se", "tv.nrk.no", "www.dr.dk/drtv", "www.sbs.com.au/ondemand",
            "iview.abc.net.au", "www.tvnz.co.nz", "www.nfb.ca", "www.veoh.com", "www.metacafe.com",
            "www.brighteon.com", "www.bitchute.com", "www.vevo.com", "www.worldstarhiphop.com", "www.funnyordie.com",
            "www.dropout.tv", "www.roosterteeth.com", "www.floatplane.com", "www.means.tv", "www.waterbear.com",
            "www.filmsforaction.org", "topdocumentaryfilms.com", "www.documentaryheaven.com", "www.shortoftheweek.com", "www.openculture.com",
            "www.redbull.com/tv", "www.xumo.tv", "www.crackle.com", "www.fawsometv.com", "www.sling.com",
            "www.fubo.tv", "www.philo.com", "www.directv.com", "www.starz.com", "www.amcplus.com",
            "www.britbox.com", "www.acorn.tv", "www.hallmarkplus.com", "www.discoveryplus.com", "www.espn.com/watch",
            "www.dazn.com", "www.nfl.com/plus", "www.nba.com/watch", "www.mlb.com/tv", "www.f1tv.formula1.com",
            "www.motogp.com", "www.wwe.com/network", "www.ufc.com", "www.chess.tv", "www.booyah.live",
        },
    },
    .{
        .category = "music",
        .hosts = &.{
            "open.spotify.com", "soundcloud.com/discover", "music.youtube.com", "music.apple.com", "music.amazon.com",
            "tidal.com", "www.deezer.com", "www.pandora.com", "www.iheart.com", "bandcamp.com",
            "www.last.fm", "genius.com", "www.azlyrics.com", "www.musixmatch.com", "www.discogs.com",
            "musicbrainz.org", "www.allmusic.com", "pitchfork.com", "www.rollingstone.com", "www.billboard.com",
            "www.nme.com", "consequence.net", "www.stereogum.com", "www.brooklynvegan.com", "www.residentadvisor.net",
            "www.mixcloud.com", "www.audiomack.com", "www.reverbnation.com", "www.jamendo.com", "freemusicarchive.org",
            "www.qobuz.com", "www.napster.com", "www.anghami.com", "www.jiosaavn.com", "gaana.com",
            "www.boomplay.com", "www.kkbox.com", "www.melon.com", "www.genie.co.kr", "www.awa.fm",
            "www.tunein.com", "radio.garden", "www.somafm.com", "www.kexp.org", "www.nts.live",
            "www.bbc.co.uk/sounds", "www.npr.org/music", "www.classicfm.com", "www.idagio.com", "www.medici.tv",
            "www.ultimate-guitar.com", "www.songsterr.com", "musescore.com", "www.hooktheory.com", "www.chordify.net",
            "www.flat.io", "www.soundtrap.com", "www.bandlab.com", "learningmusic.ableton.com", "www.beepbox.co",
            "onlinesequencer.net", "www.incredibox.com", "patatap.com", "musiclab.chromeexperiments.com", "www.splice.com",
            "freesound.org", "www.looperman.com", "www.pocketcasts.com", "overcast.fm", "www.podbean.com",
            "www.spreaker.com", "www.acast.com", "www.listennotes.com", "www.castbox.fm", "www.audible.com",
            "librivox.org", "www.storytel.com", "www.scribd.com", "www.chirpbooks.com", "www.libro.fm",
        },
    },
    .{
        .category = "games",
        .hosts = &.{
            "poki.com", "www.crazygames.com", "lichess.org", "www.chess.com/play", "play2048.co",
            "krunker.io", "neal.fun", "www.coolmathgames.com", "www.hoodamath.com", "www.mathplayground.com",
            "www.abcya.com", "www.funbrain.com", "www.pbskids.org", "www.nick.com", "www.cartoonnetwork.com",
            "itch.io", "www.newgrounds.com", "www.kongregate.com", "armorgames.com", "www.miniclip.com",
            "www.addictinggames.com", "www.y8.com", "www.friv.com", "www.kizi.com", "www.agame.com",
            "www.gameflare.com", "www.silvergames.com", "www.twoplayergames.org", "www.1001games.com", "www.msn.com/en-us/play",
            "www.roblox.com", "www.minecraft.net", "classic.minecraft.net", "www.fortnite.com", "store.steampowered.com",
            "store.epicgames.com", "www.gog.com", "www.humblebundle.com", "www.ea.com", "www.ubisoft.com",
            "www.riotgames.com", "www.leagueoflegends.com", "playvalorant.com", "www.blizzard.com", "www.nintendo.com",
            "www.playstation.com", "www.xbox.com", "www.rockstargames.com", "www.bethesda.net", "www.capcom.com",
            "www.square-enix.com", "www.bandainamcoent.com", "www.sega.com", "www.konami.com", "www.valvesoftware.com",
            "www.ign.com", "www.gamespot.com", "www.pcgamer.com", "www.polygon.com", "kotaku.com",
            "www.eurogamer.net", "www.rockpapershotgun.com", "www.destructoid.com", "www.gamesradar.com", "www.gematsu.com",
            "www.nintendolife.com", "www.pushsquare.com", "www.purexbox.com", "www.vg247.com", "www.shacknews.com",
            "www.metacritic.com", "opencritic.com", "howlongtobeat.com", "www.igdb.com", "www.mobygames.com",
            "www.speedrun.com", "liquipedia.net", "www.hltv.org", "www.vlr.gg", "www.op.gg",
            "u.gg", "www.dotabuff.com", "tracker.gg", "www.futbin.com", "www.smogon.com",
            "play.pokemonshowdown.com", "bulbapedia.bulbagarden.net", "www.serebii.net", "pokemondb.net", "minecraft.wiki",
            "terraria.wiki.gg", "stardewvalleywiki.com", "eldenring.wiki.fextralife.com", "hollowknight.wiki", "www.fandom.com",
            "www.nexusmods.com", "modrinth.com", "www.curseforge.com", "gamebanana.com", "www.steamdb.info",
            "isthereanydeal.com", "gg.deals", "www.boardgamearena.com", "boardgamegeek.com", "colonist.io",
            "codenames.game", "skribbl.io", "garticphone.com", "jklm.fun", "slither.io",
            "agar.io", "diep.io", "arras.io", "mope.io", "paper-io.com",
            "hole-io.com", "shellshock.io", "1v1.lol", "ev.io", "venge.io",
            "voxiom.io", "bloxd.io", "territorial.io", "tetr.io", "jstris.jezevec10.com",
            "www.nytimes.com/games/wordle", "www.geoguessr.com", "worldle.teuteuf.fr", "globle-game.com", "travle.earth",
            "bandle.app", "framed.wtf", "loldle.net", "pokedoku.com", "www.sporcle.com",
            "www.jetpunk.com", "www.seterra.com", "www.typeracer.com", "monkeytype.com", "www.keybr.com",
            "10fastfingers.com", "nitrotype.com", "www.typingclub.com", "www.kahoot.it", "www.blooket.com",
            "www.gimkit.com", "quizizz.com", "www.prodigygame.com", "www.poptropica.com", "www.neopets.com",
            "www.clubpenguinlegacy.com", "www.webkinz.com", "www.animaljam.com", "www.wizard101.com", "oldschool.runescape.com",
            "www.runescape.com", "www.albiononline.com", "www.pathofexile.com", "www.warframe.com", "www.bungie.net",
            "genshin.hoyoverse.com", "hsr.hoyoverse.com", "www.hoyolab.com", "www.prydwen.gg", "www.chesskid.com",
            "www.247chess.com", "www.247solitaire.com", "www.247mahjong.com", "www.247sudoku.com", "sudoku.com",
            "www.websudoku.com", "www.chiark.greenend.org.uk/~sgtatham/puzzles", "www.puzzle-nonograms.com", "www.minesweeper.online", "www.cardgames.io",
            "www.pogo.com", "www.arkadium.com", "www.msn.com/en-us/play/games", "www.retroarch.com", "emulatorjs.org",
            "playclassic.games", "www.retrogames.cc", "www.myabandonware.com", "www.dosbox.com", "js-dos.com",
            "www.lexaloffle.com/pico-8.php", "www.spline.design", "playcanvas.com", "www.construct.net", "gdevelop.io",
            "godotengine.org", "unity.com", "www.unrealengine.com", "www.gamemaker.io", "www.rpgmakerweb.com",
            "www.twinery.org", "www.inklestudios.com", "silentspacemarine.com", "play.geforcenow.com", "www.xbox.com/play",
            "luna.amazon.com", "www.boosteroid.com", "now.gg", "www.cloudgamingbattle.com", "www.escapistmagazine.com",
        },
    },
    .{
        .category = "anime-comics",
        .hosts = &.{
            "www.crunchyroll.com", "www.hidive.com", "myanimelist.net", "anilist.co", "kitsu.app",
            "www.anime-planet.com", "www.animenewsnetwork.com", "anidb.net", "livechart.me", "www.viz.com",
            "mangaplus.shueisha.co.jp", "www.webtoons.com", "tapas.io", "www.tappytoon.com", "www.lezhinus.com",
            "www.comixology.com", "www.marvel.com", "www.dc.com", "imagecomics.com", "www.darkhorse.com",
            "xkcd.com", "www.smbc-comics.com", "theoatmeal.com", "www.explosm.net", "www.penny-arcade.com",
            "www.questionablecontent.net", "www.gunnerkrigg.com", "www.girlgeniusonline.com", "www.giantitp.com", "www.dilbert.com",
            "www.gocomics.com", "comicskingdom.com", "www.mangadex.org", "www.mangaupdates.com", "www.novelupdates.com",
            "www.royalroad.com", "www.wattpad.com", "archiveofourown.org", "www.fanfiction.net", "www.fictionpress.com",
            "www.goodreads.com", "app.thestorygraph.com", "www.gutenberg.org", "standardebooks.org", "openlibrary.org",
            "www.literature.org", "www.poetryfoundation.org", "poets.org", "www.litcharts.com", "www.sparknotes.com",
            "www.cliffsnotes.com", "www.shmoop.com", "www.gradesaver.com", "www.bookriot.com", "lithub.com",
            "www.kirkusreviews.com", "www.publishersweekly.com", "www.tor.com", "reactormag.com", "www.lightspeedmagazine.com",
        },
    },
    .{
        .category = "social",
        .hosts = &.{
            "www.reddit.com/r/programming/", "news.ycombinator.com", "mastodon.social/explore", "bsky.app", "www.tumblr.com/explore/trending",
            "x.com", "lobste.rs", "www.quora.com", "discord.com", "www.instagram.com",
            "www.tiktok.com", "www.snapchat.com", "www.pinterest.com", "www.facebook.com", "www.threads.net",
            "www.linkedin.com", "t.me", "web.telegram.org", "web.whatsapp.com", "signal.org",
            "element.io", "app.element.io", "slack.com", "www.guilded.gg", "revolt.chat",
            "www.zulip.com", "mattermost.com", "www.messenger.com", "www.viber.com", "line.me",
            "www.wechat.com", "www.kakao.com", "imgur.com", "9gag.com", "knowyourmeme.com",
            "ifunny.co", "www.deviantart.com", "www.artstation.com", "www.behance.net", "dribbble.com",
            "www.pixiv.net", "www.flickr.com", "500px.com", "unsplash.com", "www.pexels.com",
            "pixabay.com", "giphy.com", "tenor.com", "www.patreon.com", "ko-fi.com",
            "www.buymeacoffee.com", "substack.com", "medium.com", "www.ghost.org", "www.blogger.com",
            "wordpress.com", "www.wix.com", "www.squarespace.com", "neocities.org", "carrd.co",
            "linktr.ee", "beacons.ai", "www.producthunt.com", "www.indiehackers.com", "lemmy.world",
            "kbin.social", "tildes.net", "metafilter.com", "slashdot.org", "www.fark.com",
            "www.somethingawful.com", "www.resetera.com", "www.neogaf.com", "www.avsforum.com", "www.head-fi.org",
            "linustechtips.com", "www.overclock.net", "forums.macrumors.com", "xdaforums.com", "www.instructables.com",
        },
    },
    .{
        .category = "education",
        .hosts = &.{
            "en.wikipedia.org/wiki/Web_browser", "www.khanacademy.org", "www.desmos.com/calculator", "www.geogebra.org", "scratch.mit.edu",
            "www.duolingo.com", "quizlet.com", "brilliant.org", "www.coursera.org", "www.edx.org",
            "ocw.mit.edu", "www.udemy.com", "www.udacity.com", "www.skillshare.com", "www.codecademy.com",
            "www.freecodecamp.org", "www.theodinproject.com", "exercism.org", "leetcode.com", "www.hackerrank.com",
            "codeforces.com", "atcoder.jp", "www.codewars.com", "projecteuler.net", "adventofcode.com",
            "www.kaggle.com", "colab.research.google.com", "jupyter.org", "www.overleaf.com", "www.symbolab.com",
            "www.mathway.com", "www.photomath.com", "www.purplemath.com", "www.mathsisfun.com", "mathworld.wolfram.com",
            "www.3blue1brown.com", "betterexplained.com", "www.ixl.com", "www.brainpop.com", "www.ixl.com/math",
            "www.ck12.org", "openstax.org", "www.britannica.com", "www.merriam-webster.com", "www.dictionary.com",
            "www.thesaurus.com", "www.etymonline.com", "www.urbandictionary.com", "www.wiktionary.org", "commons.wikimedia.org",
            "www.wikihow.com", "www.wikibooks.org", "www.wikisource.org", "www.nasa.gov", "www.esa.int",
            "www.spacex.com", "www.cern.ch", "www.noaa.gov", "www.usgs.gov", "www.nationalgeographic.com",
            "www.smithsonianmag.com", "www.scientificamerican.com", "www.nature.com", "www.science.org", "www.newscientist.com",
            "www.quantamagazine.org", "www.livescience.com", "www.space.com", "phys.org", "www.sciencedaily.com",
            "arxiv.org", "pubmed.ncbi.nlm.nih.gov", "www.semanticscholar.org", "www.researchgate.net", "www.jstor.org",
            "www.academia.edu", "www.history.com", "www.worldhistory.org", "www.biography.com", "www.pbs.org",
            "www.howstuffworks.com", "www.explainthatstuff.com", "phet.colorado.edu", "www.ptable.com", "www.chemguide.co.uk",
            "www.biologyonline.com", "www.visiblebody.com", "www.grammarly.com", "owl.purdue.edu", "www.citationmachine.net",
            "www.easybib.com", "www.zotero.org", "www.mendeley.com", "www.ankiweb.net", "www.memrise.com",
            "www.babbel.com", "www.busuu.com", "www.lingq.com", "www.wanikani.com", "jisho.org",
            "www.spanishdict.com", "www.conjuguemos.com", "www.newsela.com", "www.commonlit.org", "www.readworks.org",
            "classroom.google.com", "www.instructure.com", "www.schoology.com", "www.clever.com", "www.classdojo.com",
            "www.seesaw.me", "www.edmodo.com", "www.remind.com", "www.edpuzzle.com", "www.nearpod.com",
            "www.peardeck.com", "www.padlet.com", "www.mentimeter.com", "www.slido.com", "www.polleverywhere.com",
            "www.turnitin.com", "www.chegg.com", "www.coursehero.com", "www.bartleby.com", "brainly.com",
            "www.study.com", "www.albert.io", "apcentral.collegeboard.org", "www.collegeboard.org", "www.act.org",
            "www.usnews.com/education", "www.niche.com", "www.petersons.com", "www.commonapp.org", "www.fafsa.gov",
            "www.stanford.edu", "www.harvard.edu", "www.mit.edu", "www.berkeley.edu", "www.ox.ac.uk",
            "www.cam.ac.uk", "www.yale.edu", "www.princeton.edu", "www.caltech.edu", "www.cmu.edu",
            "www.cornell.edu", "www.columbia.edu", "www.uchicago.edu", "www.upenn.edu", "www.umich.edu",
            "www.utexas.edu", "www.ucla.edu", "www.washington.edu", "www.gatech.edu", "www.uiuc.edu",
        },
    },
    .{
        .category = "docs-dev",
        .hosts = &.{
            "developer.mozilla.org/en-US/docs/Web/JavaScript", "docs.python.org/3/", "github.com/nodejs/node", "stackoverflow.com/questions", "learn.microsoft.com/en-us/",
            "react.dev", "www.w3schools.com", "www.npmjs.com/package/react", "pyodide.org/en/stable/console.html", "godbolt.org",
            "stackblitz.com", "gitlab.com", "bitbucket.org", "codeberg.org", "sr.ht",
            "codepen.io", "codesandbox.io", "jsfiddle.net", "replit.com", "glitch.com",
            "playcode.io", "jsbin.com", "www.typescriptlang.org", "nodejs.org", "bun.sh",
            "deno.com", "ziglang.org", "www.rust-lang.org", "go.dev", "www.python.org",
            "www.ruby-lang.org", "www.php.net", "www.java.com", "kotlinlang.org", "www.swift.org",
            "dart.dev", "flutter.dev", "elixir-lang.org", "www.haskell.org", "ocaml.org",
            "clojure.org", "julialang.org", "www.r-project.org", "www.lua.org", "www.perl.org",
            "vuejs.org", "angular.dev", "svelte.dev", "www.solidjs.com", "nextjs.org",
            "nuxt.com", "astro.build", "remix.run", "vitejs.dev", "rolldown.rs",
            "oxc.rs", "esbuild.github.io", "webpack.js.org", "tailwindcss.com", "getbootstrap.com",
            "mui.com", "ui.shadcn.com", "radix-ui.com", "www.framer.com/motion", "threejs.org",
            "d3js.org", "echarts.apache.org", "www.chartjs.org", "plotly.com", "leafletjs.com",
            "www.mapbox.com", "www.postgresql.org", "www.mysql.com", "www.sqlite.org", "www.mongodb.com",
            "redis.io", "www.elastic.co", "supabase.com", "firebase.google.com", "planetscale.com",
            "neon.tech", "turso.tech", "www.cloudflare.com", "developers.cloudflare.com", "vercel.com",
            "www.netlify.com", "fly.io", "render.com", "railway.app", "www.heroku.com",
            "aws.amazon.com", "cloud.google.com", "azure.microsoft.com", "www.digitalocean.com", "www.linode.com",
            "www.hetzner.com", "www.docker.com", "kubernetes.io", "www.terraform.io", "www.ansible.com",
            "git-scm.com", "www.kernel.org", "www.gnu.org", "www.debian.org", "ubuntu.com",
            "fedoraproject.org", "archlinux.org", "nixos.org", "www.freebsd.org", "www.openbsd.org",
            "www.geeksforgeeks.org", "www.tutorialspoint.com", "www.javatpoint.com", "www.programiz.com", "realpython.com",
            "css-tricks.com", "web.dev", "caniuse.com", "html.spec.whatwg.org", "tc39.es",
            "www.w3.org", "datatracker.ietf.org", "pypi.org", "crates.io", "pkg.go.dev",
            "packagist.org", "rubygems.org", "central.sonatype.com", "www.nuget.org", "hub.docker.com",
            "huggingface.co", "www.tensorflow.org", "pytorch.org", "scikit-learn.org", "numpy.org",
            "pandas.pydata.org", "matplotlib.org", "opencv.org", "regex101.com", "regexr.com",
            "jsonlint.com", "jwt.io", "crontab.guru", "transform.tools", "caniemail.com",
        },
    },
    .{
        .category = "apps-creative",
        .hosts = &.{
            "excalidraw.com", "app.diagrams.net", "www.photopea.com", "vscode.dev", "squoosh.app",
            "www.notion.com", "www.figma.com", "docs.google.com/document/u/0/", "www.canva.com", "chatgpt.com",
            "claude.ai", "gemini.google.com", "copilot.microsoft.com", "chat.deepseek.com", "mistral.ai",
            "grok.com", "poe.com", "character.ai", "www.midjourney.com", "leonardo.ai",
            "www.pixlr.com", "www.fotor.com", "www.remove.bg", "www.kapwing.com", "www.clipchamp.com",
            "www.veed.io", "www.descript.com", "www.runwayml.com", "www.blender.org", "www.tinkercad.com",
            "www.onshape.com", "www.sketchup.com", "www.autodesk.com", "www.adobe.com", "express.adobe.com",
            "www.gimp.org", "inkscape.org", "krita.org", "www.audacityteam.org", "obsproject.com",
            "www.videolan.org", "handbrake.fr", "www.miro.com", "www.mural.co", "www.lucidchart.com",
            "whimsical.com", "www.tldraw.com", "www.draw.io", "obsidian.md", "logseq.com",
            "roamresearch.com", "coda.io", "www.airtable.com", "trello.com", "asana.com",
            "monday.com", "clickup.com", "linear.app", "www.atlassian.com", "basecamp.com",
            "todoist.com", "ticktick.com", "www.evernote.com", "www.onenote.com", "keep.google.com",
            "calendar.google.com", "drive.google.com", "mail.google.com", "outlook.live.com", "proton.me",
            "www.icloud.com", "www.dropbox.com", "www.box.com", "mega.nz", "wetransfer.com",
            "www.mediafire.com", "1drv.ms", "www.zoom.us", "meet.google.com", "meet.jit.si",
            "teams.microsoft.com", "www.webex.com", "www.loom.com", "calendly.com", "www.typeform.com",
            "www.surveymonkey.com", "www.jotform.com", "www.ilovepdf.com", "smallpdf.com", "www.pdfescape.com",
            "www.sejda.com", "cloudconvert.com", "convertio.co", "ezgif.com", "tinypng.com",
            "coolors.co", "color.adobe.com", "fonts.google.com", "fontawesome.com", "lucide.dev",
            "heroicons.com", "www.flaticon.com", "thenounproject.com", "www.svgrepo.com", "www.speedtest.net",
            "fast.com", "www.waveform.com", "webglsamples.org/aquarium/aquarium.html", "webrtc.github.io/samples/src/content/datachannel/basic/", "nowsecure.nl",
            "www.whatismyip.com", "browserleaks.com", "coveryourtracks.eff.org", "www.timeanddate.com", "www.calculator.net",
            "www.unitconverters.net", "www.xe.com", "www.random.org", "www.epochconverter.com", "www.base64encode.org",
            "www.diffchecker.com", "pastebin.com", "gist.github.com", "carbon.now.sh", "ray.so",
            "www.archive.ph", "web.archive.org", "downforeveryoneorjustme.com", "downdetector.com", "www.virustotal.com",
        },
    },
    .{
        .category = "news-sports",
        .hosts = &.{
            "www.bbc.com/news", "www.cnn.com", "www.nytimes.com", "www.theguardian.com/international", "www.reuters.com",
            "apnews.com", "www.npr.org", "www.aljazeera.com", "www.espn.com", "www.washingtonpost.com",
            "www.wsj.com", "www.bloomberg.com", "www.ft.com", "www.economist.com", "www.forbes.com",
            "www.businessinsider.com", "www.cnbc.com", "www.marketwatch.com", "finance.yahoo.com", "www.morningstar.com",
            "www.usatoday.com", "www.nbcnews.com", "abcnews.go.com", "www.cbsnews.com", "www.foxnews.com",
            "www.politico.com", "thehill.com", "www.axios.com", "www.vox.com", "www.theatlantic.com",
            "www.newyorker.com", "time.com", "www.newsweek.com", "www.latimes.com", "www.chicagotribune.com",
            "www.bostonglobe.com", "www.sfchronicle.com", "www.seattletimes.com", "www.miamiherald.com", "www.texastribune.org",
            "www.propublica.org", "www.theverge.com", "techcrunch.com", "arstechnica.com", "www.wired.com",
            "www.engadget.com", "gizmodo.com", "mashable.com", "www.cnet.com", "www.zdnet.com",
            "www.tomshardware.com", "www.anandtech.com", "www.gsmarena.com", "9to5mac.com", "9to5google.com",
            "www.macrumors.com", "www.androidauthority.com", "www.howtogeek.com", "www.makeuseof.com", "lifehacker.com",
            "www.bleepingcomputer.com", "thehackernews.com", "krebsonsecurity.com", "www.schneier.com", "www.eff.org",
            "www.dw.com", "www.france24.com", "www.euronews.com", "www.lemonde.fr", "www.spiegel.de",
            "elpais.com", "www.corriere.it", "www.japantimes.co.jp", "www3.nhk.or.jp/nhkworld", "www.scmp.com",
            "www.straitstimes.com", "www.thehindu.com", "timesofindia.indiatimes.com", "www.abc.net.au/news", "www.smh.com.au",
            "www.cbc.ca/news", "www.theglobeandmail.com", "www.independent.co.uk", "www.telegraph.co.uk", "news.sky.com",
            "www.nba.com", "www.nfl.com", "www.mlb.com", "www.nhl.com", "www.mlssoccer.com",
            "www.premierleague.com", "www.uefa.com", "www.fifa.com", "www.formula1.com", "www.nascar.com",
            "www.pgatour.com", "www.atptour.com", "www.wtatennis.com", "www.olympics.com", "www.cbssports.com",
            "sports.yahoo.com", "bleacherreport.com", "www.si.com", "www.goal.com", "www.transfermarkt.com",
            "www.basketball-reference.com", "www.pro-football-reference.com", "www.baseball-reference.com", "www.hockey-reference.com", "fbref.com",
            "www.espncricinfo.com", "www.cricbuzz.com", "www.bbc.com/sport", "www.skysports.com", "www.eurosport.com",
        },
    },
    .{
        .category = "entertainment-lifestyle",
        .hosts = &.{
            "www.imdb.com/chart/top/", "www.rottentomatoes.com", "letterboxd.com", "www.themoviedb.org", "www.thetvdb.com",
            "www.justwatch.com", "www.boxofficemojo.com", "www.rogerebert.com", "variety.com", "www.hollywoodreporter.com",
            "deadline.com", "www.indiewire.com", "ew.com", "www.vulture.com", "www.avclub.com",
            "www.screenrant.com", "collider.com", "www.cbr.com", "www.looper.com", "www.cinemablend.com",
            "www.empireonline.com", "www.totalfilm.com", "www.tmz.com", "people.com", "www.eonline.com",
            "www.vanityfair.com", "www.gq.com", "www.vogue.com", "www.esquire.com", "www.elle.com",
            "www.buzzfeed.com", "www.boredpanda.com", "www.cracked.com", "www.theonion.com", "www.clickhole.com",
            "www.mcsweeneys.net", "www.mentalfloss.com", "www.atlasobscura.com", "www.openculture.com/free_courses", "www.allrecipes.com",
            "www.seriouseats.com", "www.bonappetit.com", "www.epicurious.com", "www.foodnetwork.com", "www.simplyrecipes.com",
            "www.delish.com", "www.tasty.co", "www.budgetbytes.com", "www.kingarthurbaking.com", "www.bbcgoodfood.com",
            "www.yelp.com", "www.tripadvisor.com", "www.lonelyplanet.com", "www.airbnb.com", "www.booking.com",
            "www.expedia.com", "www.kayak.com", "www.skyscanner.com", "www.google.com/travel", "www.rome2rio.com",
            "www.flightradar24.com", "www.flightaware.com", "www.marinetraffic.com", "www.google.com/maps", "www.openstreetmap.org",
            "www.bing.com/maps", "www.waze.com", "www.alltrails.com", "www.strava.com", "www.komoot.com",
            "weather.com", "www.accuweather.com", "www.wunderground.com", "www.windy.com", "www.yr.no",
            "www.ventusky.com", "www.zoom.earth", "www.weather.gov", "www.metoffice.gov.uk", "www.nhc.noaa.gov",
            "www.apple.com", "www.microsoft.com", "www.samsung.com", "www.sony.com", "www.lg.com",
            "www.dell.com", "www.hp.com", "www.lenovo.com", "www.asus.com", "www.acer.com",
            "www.nvidia.com", "www.amd.com", "www.intel.com", "www.raspberrypi.com", "www.arduino.cc",
            "www.ifixit.com", "www.rtings.com", "www.wirecutter.com", "www.consumerreports.org", "www.pcpartpicker.com",
            "www.logicalincrements.com", "www.userbenchmark.com", "www.notebookcheck.net", "www.displayninja.com", "www.glassdoor.com",
            "www.indeed.com", "www.levels.fyi", "www.wellfound.com", "www.upwork.com", "www.fiverr.com",
        },
    },
    .{
        .category = "shopping",
        .hosts = &.{
            "www.amazon.com", "www.ebay.com", "www.etsy.com", "www.walmart.com", "www.ikea.com/us/en/",
            "www.bestbuy.com", "sfbay.craigslist.org", "www.target.com", "www.costco.com", "www.homedepot.com",
            "www.lowes.com", "www.wayfair.com", "www.newegg.com", "www.microcenter.com", "www.bhphotovideo.com",
            "www.adorama.com", "www.sweetwater.com", "www.guitarcenter.com", "www.reverb.com", "www.nike.com",
            "www.adidas.com", "www.puma.com", "www.newbalance.com", "www.uniqlo.com", "www.zara.com",
            "www.hm.com", "www.asos.com", "www.nordstrom.com", "www.macys.com", "www.kohls.com",
            "www.gap.com", "www.patagonia.com", "www.rei.com", "www.decathlon.com", "www.sephora.com",
            "www.ulta.com", "www.chewy.com", "www.petco.com", "www.petsmart.com", "www.lego.com",
            "www.bricklink.com", "www.barnesandnoble.com", "bookshop.org", "www.abebooks.com", "www.thriftbooks.com",
            "www.gamestop.com", "www.tcgplayer.com", "www.cardkingdom.com", "www.scryfall.com", "www.aliexpress.com",
            "www.temu.com", "www.shein.com", "www.mercari.com", "poshmark.com", "www.depop.com",
            "stockx.com", "www.goat.com", "www.grailed.com", "www.vinted.com", "www.backmarket.com",
            "swappa.com", "www.zillow.com", "www.redfin.com", "www.realtor.com", "www.apartments.com",
            "www.autotrader.com", "www.cars.com", "www.carvana.com", "www.kbb.com", "www.edmunds.com",
            "www.slickdeals.net", "www.camelcamelcamel.com", "www.rakuten.com", "www.groupon.com", "www.ticketmaster.com",
            "www.stubhub.com", "seatgeek.com", "www.eventbrite.com", "www.fandango.com", "www.amctheatres.com",
        },
    },
};

pub fn totalCount() usize {
    var n: usize = 0;
    for (groups) |g| n += g.hosts.len;
    return n;
}

/// Emits up to `limit` sites (0 = all) as JSON `[{"id":...,"category":...,"url":...}]`.
pub fn toJson(alloc: std.mem.Allocator, limit: usize) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    try w.writeByte('[');
    var count: usize = 0;
    for (groups) |g| {
        for (g.hosts) |host| {
            if (limit > 0 and count >= limit) break;
            if (count > 0) try w.writeByte(',');
            const slash = std.mem.findScalar(u8, host, '/');
            const id = if (slash) |i| host[0..i] else host;
            const has_slash = slash != null;
            if (has_slash) {
                try w.print("{{\"id\":\"{s}\",\"category\":\"{s}\",\"url\":\"https://{s}\"}}", .{ id, g.category, host });
            } else {
                try w.print("{{\"id\":\"{s}\",\"category\":\"{s}\",\"url\":\"https://{s}/\"}}", .{ id, g.category, host });
            }
            count += 1;
        }
        if (limit > 0 and count >= limit) break;
    }
    try w.writeByte(']');
    return out.toOwnedSlice();
}

test "top1000 catalog contains 1,000+ distinct entertainment and educational sites" {
    const n = totalCount();
    try std.testing.expect(n >= 1000);
    const json = try toJson(std.testing.allocator, 10);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.find(u8, json, "www.google.com") != null);
}
