// Run with the repository's unchanged PhoneToolCatalog.kt and Json.kt.
import top.frankfurtlin.dshpocket.phone.PhoneToolCatalog
import top.frankfurtlin.dshpocket.phone.Json
fun main() { print(Json.write(PhoneToolCatalog.listJson())) }
