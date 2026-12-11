/// Identidad de marca específica para la cuenta de Diservenca (colores,
/// favicon). Centralizado aquí para no duplicar la lógica de "es esta
/// empresa" ni el ícono en cada pantalla que lo necesita.
library;

bool isDiservenca(String companyName) =>
    companyName.trim().toLowerCase() == 'diservenca';

/// Favicon de Diservenca: la "D" de su logo (web/favicon.png). El parámetro evita que el navegador
/// siga mostrando el ícono anterior desde su caché.
const String diservencaFaviconDataUri = 'favicon.png?v=2';
