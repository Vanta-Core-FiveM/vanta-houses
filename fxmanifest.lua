fx_version 'cerulean'
game 'gta5'
lua54 'yes'
name 'vanta-houses'
author 'Vanta Core (based on qb-houses by Kakarot)'
description 'Player housing for Vanta Core: buying, keys, doorbell, stash, wardrobe, furniture and police rams, all checked by the server'
version '2.0.0'
repository 'https://github.com/Vanta-Core-FiveM/vanta-houses'

-- Resources that use qb-houses's events, callbacks and exports (hasKey) keep working.
provide 'qb-houses'

shared_scripts {
    '@vanta-core/shared/locale.lua',
    'locales/en.lua',
    'locales/*.lua',
    'config.lua',
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server/main.lua',
}

client_scripts {
    'lib/client.lua',
    'lib/zones.lua',
    'client/decorate.lua',
    'client/main.lua',
}

ui_page 'html/index.html'

files {
    'html/index.html',
    'html/vanta.css',
    'html/houses.css',
    'html/icons.js',
    'html/app.js',
}

dependencies {
    'vanta-core',
    'oxmysql',
    'vanta-interior',
}
